import XCTest
import ViernesCore
@testable import Viernes

/// Pruebas de unidad (app, simulador) del motor Ollama con un servidor de prueba: respuestas reales de Ollama 0.40.16 capturadas con
/// curl, sin red ni PC. No prueban la conexión por Wi-Fi desde un iPhone.
private final class StubState: @unchecked Sendable {
    private let lock = NSLock()
    private var queued: [(status: Int, body: String)] = []
    private var failure: URLError?
    private var sentBodies: [Data] = []
    private var sentPaths: [String] = []

    func reset(responses: [(status: Int, body: String)] = [], failure: URLError? = nil) {
        lock.withLock {
            queued = responses
            self.failure = failure
            sentBodies = []
            sentPaths = []
        }
    }

    func take(path: String, body: Data?) -> (status: Int, body: String, failure: URLError?) {
        lock.withLock {
            sentPaths.append(path)
            if let body = body { sentBodies.append(body) }
            if let failure = failure { return (0, "", failure) }
            let next = queued.isEmpty ? (status: 500, body: "{}") : queued.removeFirst()
            return (next.status, next.body, nil)
        }
    }

    var paths: [String] { lock.withLock { sentPaths } }
    var bodies: [Data] { lock.withLock { sentBodies } }
}

private final class OllamaStubProtocol: URLProtocol {
    static let state = StubState()

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    static func readBody(_ request: URLRequest) -> Data? {
        if let body = request.httpBody { return body }
        guard let stream = request.httpBodyStream else { return nil }
        stream.open()
        defer { stream.close() }
        var data = Data()
        var buffer = [UInt8](repeating: 0, count: 4_096)
        while stream.hasBytesAvailable {
            let count = stream.read(&buffer, maxLength: buffer.count)
            if count <= 0 { break }
            data.append(buffer, count: count)
        }
        return data
    }

    override func startLoading() {
        let path = request.url?.path ?? ""
        let reply = Self.state.take(path: path, body: Self.readBody(request))
        if let failure = reply.failure {
            client?.urlProtocol(self, didFailWithError: failure)
            return
        }
        let url = request.url ?? URL(fileURLWithPath: "/")
        let http = HTTPURLResponse(url: url, statusCode: reply.status, httpVersion: "HTTP/1.1", headerFields: ["Content-Type": "application/x-ndjson"])!
        client?.urlProtocol(self, didReceive: http, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(reply.body.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}

final class OllamaEngineTests: XCTestCase {
    private let settings = OllamaSettings(host: "192.168.1.50", port: 11_434, model: "qwen3:8b")

    private let realStream = [
        #"{"model":"qwen3:8b","created_at":"2026-12-01T15:20:34.4512008Z","message":{"role":"assistant","content":"Hola"},"done":false}"#,
        #"{"model":"qwen3:8b","created_at":"2026-12-01T15:20:34.6930505Z","message":{"role":"assistant","content":"."},"done":false}"#,
        #"{"model":"qwen3:8b","created_at":"2026-12-01T15:20:34.9182283Z","message":{"role":"assistant","content":""},"done":true,"done_reason":"stop","total_duration":26404487100,"load_duration":23469366800,"prompt_eval_count":49,"prompt_eval_cached_count":0,"prompt_eval_duration":2418032000,"eval_count":3,"eval_duration":462341000}"#
    ].joined(separator: "\n") + "\n"

    override func setUp() {
        super.setUp()
        OllamaStubProtocol.state.reset()
    }

    private func stubSession() -> URLSession {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [OllamaStubProtocol.self]
        return URLSession(configuration: configuration)
    }

    private func makeEngine(_ settings: OllamaSettings? = nil) -> OllamaEngine {
        let chosen = settings ?? self.settings
        return OllamaEngine(descriptor: ModelCatalog.ollamaDescriptor(model: chosen.model), settings: chosen, session: stubSession())
    }

    private func run(_ engine: LanguageModelEngine) async -> (text: String, error: Error?) {
        let request = GenerationRequest(system: "Eres Viernes.", turns: [ChatTurn(role: .user, content: "Di hola")])
        var text = ""
        do {
            for try await piece in engine.generate(request) { text += piece }
            return (text, nil)
        } catch {
            return (text, error)
        }
    }

    private func message(_ error: Error?) -> String {
        (error as? EngineError).map { $0.localizedDescription } ?? (error?.localizedDescription ?? "")
    }

    func testStreamsTheAnswerFromChatAndAsksForNoThinking() async throws {
        OllamaStubProtocol.state.reset(responses: [(200, realStream)])
        let result = await run(makeEngine())
        XCTAssertEqual(result.text, "Hola.")
        XCTAssertNil(result.error)
        XCTAssertEqual(OllamaStubProtocol.state.paths, ["/api/chat"])
        let body = try XCTUnwrap(try JSONSerialization.jsonObject(with: try XCTUnwrap(OllamaStubProtocol.state.bodies.first)) as? [String: Any])
        XCTAssertEqual(body["think"] as? Bool, false)
        XCTAssertEqual(body["stream"] as? Bool, true)
        XCTAssertEqual((body["options"] as? [String: Any])?["num_ctx"] as? Int, 8_192)
    }

    func testToolCallsInTheTextProtocolPassThroughUntouched() async {
        let call = #"<tool>{"name":"get_weather","args":{"city":"Bogotá"}}</tool>"#
        let first = #"{"message":{"role":"assistant","content":"<tool>{\"name\":\"get_weather\","},"done":false}"#
        let second = #"{"message":{"role":"assistant","content":"\"args\":{\"city\":\"Bogotá\"}}</tool>"},"done":false}"#
        let last = #"{"message":{"role":"assistant","content":""},"done":true,"done_reason":"stop"}"#
        OllamaStubProtocol.state.reset(responses: [(200, [first, second, last].joined(separator: "\n") + "\n")])
        let result = await run(makeEngine())
        XCTAssertEqual(result.text, call)
    }

    func testAMissingModelIsExplainedWithTheFix() async {
        OllamaStubProtocol.state.reset(responses: [(404, #"{"error":"model 'nope:1b' not found"}"#)])
        let result = await run(makeEngine(OllamaSettings(host: "192.168.1.50", model: "nope:1b")))
        XCTAssertTrue(message(result.error).contains("ollama pull nope:1b"), message(result.error))
        XCTAssertEqual(result.text, "")
    }

    func testAServerThatRejectsThinkIsRetriedOnceWithoutIt() async throws {
        OllamaStubProtocol.state.reset(responses: [
            (400, #"{"error":"\"qwen3:8b\" does not support thinking"}"#),
            (200, realStream)
        ])
        let result = await run(makeEngine())
        XCTAssertEqual(result.text, "Hola.")
        XCTAssertEqual(OllamaStubProtocol.state.paths, ["/api/chat", "/api/chat"])
        let second = try XCTUnwrap(try JSONSerialization.jsonObject(with: try XCTUnwrap(OllamaStubProtocol.state.bodies.last)) as? [String: Any])
        XCTAssertNil(second["think"], "El reintento no envía el campo que el servidor rechazó")
    }

    func testAPoweredOffComputerGivesAClearErrorInsteadOfHanging() async {
        OllamaStubProtocol.state.reset(failure: URLError(.cannotConnectToHost))
        let result = await run(makeEngine())
        XCTAssertTrue(message(result.error).contains("ThinkPad"), message(result.error))
        XCTAssertTrue(message(result.error).contains("192.168.1.50:11434"))
    }

    func testAStreamThatEndsWithoutTheFinalChunkIsReportedAsIncomplete() async {
        let partial = #"{"message":{"role":"assistant","content":"Hola a to"},"done":false}"# + "\n"
        OllamaStubProtocol.state.reset(responses: [(200, partial)])
        let result = await run(makeEngine())
        XCTAssertEqual(result.text, "Hola a to")
        XCTAssertTrue(message(result.error).contains("incompleta"), message(result.error))
    }

    func testAMidStreamErrorFromOllamaIsShown() async {
        OllamaStubProtocol.state.reset(responses: [(200, #"{"error":"model requires more system memory (6.1 GiB) than is available (4.0 GiB)"}"# + "\n")])
        let result = await run(makeEngine())
        XCTAssertTrue(message(result.error).contains("memoria"), message(result.error))
    }

    func testNothingIsEverSentToAPublicOrLocalhostAddress() async {
        for host in ["8.8.8.8", "localhost", "127.0.0.1", "ejemplo.com", ""] {
            OllamaStubProtocol.state.reset(responses: [(200, realStream)])
            let engine = OllamaEngine(descriptor: ModelCatalog.ollamaDescriptor, settings: OllamaSettings(host: host), session: stubSession())
            let result = await run(engine)
            XCTAssertNotNil(result.error, host)
            XCTAssertTrue(OllamaStubProtocol.state.paths.isEmpty, "No salió ninguna petición hacia «\(host)»")
        }
    }

    func testAvailabilityReflectsWhetherAnAddressIsConfigured() async {
        let missing = OllamaEngine(descriptor: ModelCatalog.ollamaDescriptor, settings: .default, session: stubSession())
        if case .unavailable = await missing.availability() {} else { XCTFail("Sin dirección no está disponible") }
        if case .ready = await makeEngine().availability() {} else { XCTFail("Con una dirección de red local está lista") }
    }

    func testTheFactoryBuildsTheOllamaEngineAndLeavesTheOthersAlone() {
        XCTAssertTrue(EngineProvider.makeEngine(for: ModelCatalog.ollamaDescriptor, ollama: settings) is OllamaEngine)
        XCTAssertTrue(EngineProvider.makeEngine(for: ModelCatalog.cloudDescriptor, cloud: CloudBrainSettings(providerID: "groq", model: "m"), ollama: settings) is CloudEngine)
        XCTAssertTrue(EngineProvider.makeEngine(for: ModelCatalog.cloudDescriptor, cloud: CloudBrainSettings(providerID: "gemini", model: "m"), ollama: settings) is GeminiEngine)
    }

    // MARK: Probar conexión

    func testConnectionTestReadsTheRealVersionAndModels() async {
        let version = #"{"version":"0.40.16"}"#
        let tags = #"{"models":[{"name":"qwen3:8b","model":"qwen3:8b","size":5225388164,"details":{"parameter_size":"8.2B","quantization_level":"Q4_K_M"},"capabilities":["completion","tools","thinking"]},{"name":"qwen3:4b","model":"qwen3:4b","size":2497293931,"capabilities":["completion","tools","thinking"]}]}"#
        OllamaStubProtocol.state.reset(responses: [(200, version), (200, tags)])
        let report = await OllamaConnectionTester.test(settings, session: stubSession())
        XCTAssertTrue(report.ok, report.message)
        XCTAssertTrue(report.message.contains("0.40.16"))
        XCTAssertEqual(report.models.map(\.name), ["qwen3:4b", "qwen3:8b"])
        XCTAssertEqual(OllamaStubProtocol.state.paths, ["/api/version", "/api/tags"])
    }

    func testConnectionTestListsWhatIsInstalledWhenTheModelIsMissing() async {
        let tags = #"{"models":[{"name":"qwen3:4b","model":"qwen3:4b","capabilities":["completion"]}]}"#
        OllamaStubProtocol.state.reset(responses: [(200, #"{"version":"0.40.16"}"#), (200, tags)])
        let report = await OllamaConnectionTester.test(settings, session: stubSession())
        XCTAssertFalse(report.ok)
        XCTAssertTrue(report.message.contains("qwen3:4b"))
    }

    func testConnectionTestReportsAnUnreachableComputerAndRejectsBadAddressesWithoutAnyRequest() async {
        OllamaStubProtocol.state.reset(failure: URLError(.timedOut))
        let timedOut = await OllamaConnectionTester.test(settings, session: stubSession())
        XCTAssertFalse(timedOut.ok)
        XCTAssertTrue(timedOut.message.contains("no respondió"))

        OllamaStubProtocol.state.reset(responses: [(200, "{}")])
        let local = await OllamaConnectionTester.test(OllamaSettings(host: "localhost"), session: stubSession())
        XCTAssertFalse(local.ok)
        XCTAssertTrue(local.message.contains("propio iPhone"))
        XCTAssertTrue(OllamaStubProtocol.state.paths.isEmpty)
    }
}
