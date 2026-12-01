import XCTest
@testable import ViernesCore

/// Pruebas de unidad del cerebro Ollama (sin red). Las líneas del flujo y de `/api/tags` son respuestas REALES de Ollama 0.40.16
/// con qwen3:8b, capturadas con curl; no prueban la app en el iPhone ni la conexión por Wi-Fi.
final class OllamaAddressTests: XCTestCase {
    func testOnlyLocalNetworkAddressesAreAccepted() {
        for host in ["192.168.1.50", "10.0.0.5", "172.16.4.1", "169.254.1.2", "thinkpad.local", "THINKPAD", "mi-pc"] {
            XCTAssertNil(OllamaAddress.problem(host: host, port: 11_434), host)
        }
        for host in ["8.8.8.8", "ejemplo.com", "172.32.0.1", "192.169.1.1", "www.casa.net"] {
            XCTAssertEqual(OllamaAddress.problem(host: host, port: 11_434), .notLocal, host)
        }
    }

    func testLocalhostIsRejectedBecauseOnTheIPhoneItIsTheIPhone() {
        for host in ["localhost", "127.0.0.1", "127.1.2.3", "0.0.0.0"] {
            XCTAssertEqual(OllamaAddress.problem(host: host, port: 11_434), .loopback, host)
        }
        XCTAssertTrue(OllamaAddress.message(for: .loopback).contains("propio iPhone"))
    }

    func testEmptyHostAndBadPortsAreReported() {
        XCTAssertEqual(OllamaAddress.problem(host: "  ", port: 11_434), .empty)
        XCTAssertEqual(OllamaAddress.problem(host: "192.168.1.50", port: 0), .badPort)
        XCTAssertEqual(OllamaAddress.problem(host: "192.168.1.50", port: 70_000), .badPort)
        XCTAssertNil(OllamaAddress.problem(host: "192.168.1.50", port: 80), "Ollama puede estar en cualquier puerto")
    }

    func testAPastedFullAddressIsSplitIntoHostAndPort() {
        let full = OllamaAddress.split("http://192.168.1.50:11434/")
        XCTAssertEqual(full.host, "192.168.1.50")
        XCTAssertEqual(full.port, 11_434)
        let plain = OllamaAddress.split("  ThinkPad.local ")
        XCTAssertEqual(plain.host, "thinkpad.local")
        XCTAssertNil(plain.port)
    }
}

final class OllamaSettingsTests: XCTestCase {
    func testDefaultsMatchTheInstalledModelAndNothingIsConfiguredYet() {
        let settings = OllamaSettings.default
        XCTAssertEqual(settings.model, "qwen3:8b")
        XCTAssertEqual(settings.port, 11_434)
        XCTAssertTrue(settings.disableThinking)
        XCTAssertFalse(settings.isConfigured)
        XCTAssertNil(settings.url(path: "/api/chat"), "Sin dirección no hay URL")
    }

    func testBuildsPlainHTTPURLsOnlyForLocalAddresses() {
        let settings = OllamaSettings(host: "192.168.1.50")
        XCTAssertEqual(settings.url(path: "/api/chat")?.absoluteString, "http://192.168.1.50:11434/api/chat")
        XCTAssertEqual(settings.url(path: "api/tags")?.absoluteString, "http://192.168.1.50:11434/api/tags")
        XCTAssertEqual(settings.address, "192.168.1.50:11434")
        XCTAssertNil(OllamaSettings(host: "8.8.8.8").url(path: "/api/chat"), "Nunca se envía texto a una dirección pública")
        XCTAssertNil(OllamaSettings(host: "localhost").url(path: "/api/chat"))
    }

    func testSanitizingDropsPublicAddressesAndFixesTheRest() {
        XCTAssertEqual(OllamaSettings(host: "ejemplo.com").sanitized().host, "")
        XCTAssertEqual(OllamaSettings(host: "http://192.168.1.50:8080/").sanitized().port, 8_080)
        XCTAssertEqual(OllamaSettings(host: "192.168.1.50", model: "con espacios").sanitized().model, "qwen3:8b")
        XCTAssertEqual(OllamaSettings(host: "192.168.1.50", model: "hf.co/usuario/modelo:Q4_K_M").sanitized().model, "hf.co/usuario/modelo:Q4_K_M")
        XCTAssertEqual(OllamaSettings(host: "192.168.1.50", contextTokens: 10).sanitized().contextTokens, 2_048)
        XCTAssertEqual(OllamaSettings(host: "192.168.1.50", contextTokens: 999_999).sanitized().contextTokens, 32_768)
    }

    func testModelNamesAreValidatedBeforeBeingSent() {
        for good in ["qwen3:8b", "qwen3:4b", "library/qwen3:8b", "llama3.2:3b-instruct-q4_K_M"] { XCTAssertTrue(OllamaProtocol.isValidModelName(good), good) }
        for bad in ["", "a b", "qwen3\n", "modelo;rm", String(repeating: "a", count: 101), "ñandú"] { XCTAssertFalse(OllamaProtocol.isValidModelName(bad), bad) }
    }

    func testOldSavedSettingsWithoutOllamaStillLoadAndNewOnesRoundTrip() throws {
        let old = try JSONEncoder().encode(AppSettings.default)
        let decoded = try JSONDecoder().decode(AppSettings.self, from: old)
        XCTAssertNil(decoded.ollama)
        XCTAssertFalse(decoded.ollamaBrain.isConfigured)

        var settings = AppSettings.default
        settings.ollama = OllamaSettings(host: "192.168.1.50", port: 11_434, model: "qwen3:8b")
        let data = try JSONEncoder().encode(settings)
        XCTAssertEqual(try JSONDecoder().decode(AppSettings.self, from: data).ollamaBrain.address, "192.168.1.50:11434")
    }

    func testAppSettingsDropAPublicOllamaAddressAndKeepTheSelectedOllamaBrain() {
        var settings = AppSettings.default
        settings.selectedModelID = ModelCatalog.ollamaID
        settings.ollama = OllamaSettings(host: "8.8.8.8")
        let clean = settings.sanitized()
        XCTAssertEqual(clean.selectedModelID, ModelCatalog.ollamaID)
        XCTAssertEqual(clean.ollama?.host, "")
    }
}

final class OllamaProtocolTests: XCTestCase {
    private func json(_ data: Data) throws -> [String: Any] {
        try XCTUnwrap(try JSONSerialization.jsonObject(with: data) as? [String: Any])
    }

    func testChatBodyStreamsAndDisablesThinkingWithTheRightOptions() throws {
        let turns = [ChatTurn(role: .user, content: "Hola"), ChatTurn(role: .assistant, content: "Buenas"), ChatTurn(role: .user, content: "¿Qué tal?")]
        let data = try OllamaProtocol.requestBody(model: "qwen3:8b", system: "Eres Viernes.", turns: turns, maxTokens: 700, temperature: 0.6,
                                                  contextTokens: 8_192, think: false)
        let body = try json(data)
        XCTAssertEqual(body["model"] as? String, "qwen3:8b")
        XCTAssertEqual(body["stream"] as? Bool, true)
        XCTAssertEqual(body["think"] as? Bool, false)
        XCTAssertEqual(body["keep_alive"] as? String, "30m")
        let options = try XCTUnwrap(body["options"] as? [String: Any])
        XCTAssertEqual(options["num_ctx"] as? Int, 8_192, "Sin num_ctx Ollama usa un contexto pequeño y recorta el prompt en silencio")
        XCTAssertEqual(options["num_predict"] as? Int, 700)
        XCTAssertEqual(options["top_k"] as? Int, 20)
        let messages = try XCTUnwrap(body["messages"] as? [[String: Any]])
        XCTAssertEqual(messages.compactMap { $0["role"] as? String }, ["system", "user", "assistant", "user"])
        XCTAssertEqual(messages.last?["content"] as? String, "¿Qué tal?")
    }

    func testThinkFieldIsOmittedWhenNotRequestedAndQwenOptionsAreOnlyForQwen() throws {
        let turns = [ChatTurn(role: .user, content: "Hola")]
        let plain = try json(try OllamaProtocol.requestBody(model: "llama3.2:3b", system: "s", turns: turns, maxTokens: 100, temperature: 0.5,
                                                            contextTokens: 4_096, think: nil))
        XCTAssertNil(plain["think"])
        XCTAssertNil((plain["options"] as? [String: Any])?["top_k"])
    }

    func testRealStreamLinesAreParsedAndTheEmptyFinalChunkEndsTheAnswer() {
        let first = #"{"model":"qwen3:8b","created_at":"2026-12-01T15:20:34.4512008Z","message":{"role":"assistant","content":"Hola"},"done":false}"#
        let last = #"{"model":"qwen3:8b","created_at":"2026-12-01T15:20:34.9182283Z","message":{"role":"assistant","content":""},"done":true,"done_reason":"stop","total_duration":26404487100,"load_duration":23469366800,"prompt_eval_count":49,"prompt_eval_cached_count":0,"prompt_eval_duration":2418032000,"eval_count":3,"eval_duration":462341000}"#
        XCTAssertEqual(OllamaProtocol.parseStreamLine(first), .delta("Hola"))
        XCTAssertEqual(OllamaProtocol.parseStreamLine(last), .done(OllamaProtocol.Finish(reason: "stop", promptTokens: 49, outputTokens: 3)))
        XCTAssertEqual(OllamaProtocol.parseStreamLine(""), .ignore)
        XCTAssertEqual(OllamaProtocol.parseStreamLine("no es json"), .ignore)
    }

    func testTheThinkingFieldIsNeverShownAndMidStreamErrorsAreReported() {
        let thinking = #"{"model":"qwen3:8b","message":{"role":"assistant","content":"","thinking":"Veamos…"},"done":false}"#
        XCTAssertEqual(OllamaProtocol.parseStreamLine(thinking), .ignore, "El razonamiento no se muestra")
        let failure = #"{"error":"model requires more system memory (6.1 GiB) than is available (4.0 GiB)"}"#
        if case .error(let message) = OllamaProtocol.parseStreamLine(failure) {
            XCTAssertTrue(message.contains("more system memory"))
        } else {
            XCTFail("Debía ser un error")
        }
    }

    func testModelListComesFromTagsAndOmitsEmbeddingModels() throws {
        let tags = #"""
        {"models":[
         {"name":"qwen3:8b","model":"qwen3:8b","size":5225388164,"details":{"family":"qwen3","parameter_size":"8.2B","quantization_level":"Q4_K_M"},"capabilities":["completion","tools","thinking"]},
         {"name":"qwen3:4b","model":"qwen3:4b","size":2497293931,"details":{"parameter_size":"4.0B","quantization_level":"Q4_K_M"},"capabilities":["completion","tools","thinking"]},
         {"name":"nomic-embed-text:latest","model":"nomic-embed-text:latest","size":274302450,"capabilities":["embedding"]},
         {"name":"llama3.2:3b","model":"llama3.2:3b","size":2019393189}
        ]}
        """#
        let models = OllamaProtocol.parseTags(Data(tags.utf8))
        XCTAssertEqual(models.map(\.name), ["llama3.2:3b", "qwen3:4b", "qwen3:8b"])
        let qwen = try XCTUnwrap(models.first { $0.name == "qwen3:8b" })
        XCTAssertEqual(qwen.parameterSize, "8.2B")
        XCTAssertEqual(qwen.supportsThinking, true)
        XCTAssertTrue(qwen.summary.contains("Q4_K_M"))
        XCTAssertNil(models.first { $0.name == "llama3.2:3b" }?.supportsThinking, "Sin capacidades informadas no se afirma nada")
        XCTAssertTrue(OllamaProtocol.parseTags(Data("{}".utf8)).isEmpty)
    }

    func testVersionIsReadAndTheThinkParameterNeedsOllama09() {
        XCTAssertEqual(OllamaProtocol.parseVersion(Data(#"{"version":"0.40.16"}"#.utf8)), "0.40.16")
        XCTAssertNil(OllamaProtocol.parseVersion(Data("{}".utf8)))
        for version in ["0.9.0", "0.9.6", "0.10.1", "0.40.16", "1.0.0", "0.9.0-rc1"] { XCTAssertTrue(OllamaProtocol.supportsThinkParameter(version: version), version) }
        for version in ["0.8.6", "0.6.2"] { XCTAssertFalse(OllamaProtocol.supportsThinkParameter(version: version), version) }
    }

    func testHTTPErrorsAreExplainedInSpanishWithTheFix() {
        let notFound = OllamaProtocol.errorMessage(status: 404, detail: OllamaProtocol.detail(fromBody: #"{"error":"model 'nope:1b' not found"}"#), model: "nope:1b", address: "192.168.1.50:11434")
        XCTAssertTrue(notFound.contains("ollama pull nope:1b"))
        let notOllama = OllamaProtocol.errorMessage(status: 404, detail: nil, model: "qwen3:8b", address: "192.168.1.50:80")
        XCTAssertTrue(notOllama.contains("no parece ser Ollama"))
        let memory = OllamaProtocol.errorMessage(status: 500, detail: "model requires more system memory", model: "qwen3:8b", address: "x")
        XCTAssertTrue(memory.contains("memoria"))
        XCTAssertTrue(OllamaProtocol.errorMessage(status: 503, detail: nil, model: "m", address: "x").contains("ocupado"))
    }

    func testRejectedThinkIsRecognizedSoTheRequestCanBeRetriedWithoutIt() {
        XCTAssertTrue(OllamaProtocol.isThinkUnsupported(status: 400, body: #"{"error":"\"llama3.2:3b\" does not support thinking"}"#))
        XCTAssertFalse(OllamaProtocol.isThinkUnsupported(status: 400, body: #"{"error":"invalid options"}"#))
        XCTAssertFalse(OllamaProtocol.isThinkUnsupported(status: 500, body: #"{"error":"think"}"#))
    }

    func testAPoweredOffOrDisconnectedComputerGetsAClearMessage() {
        let address = "192.168.1.50:11434"
        XCTAssertTrue(OllamaProtocol.connectionMessage(code: .cannotConnectToHost, address: address).contains("¿Está encendido el ThinkPad"))
        XCTAssertTrue(OllamaProtocol.connectionMessage(code: .timedOut, address: address).contains("no respondió a tiempo"))
        XCTAssertTrue(OllamaProtocol.connectionMessage(code: .notConnectedToInternet, address: address).contains("Red local"))
        XCTAssertTrue(OllamaProtocol.connectionMessage(code: .cannotFindHost, address: address).contains("dirección IP"))
        XCTAssertTrue(OllamaProtocol.connectionMessage(code: .badServerResponse, address: address).contains(address))
    }
}

final class OllamaDiagnosisTests: XCTestCase {
    private let models = [OllamaProtocol.ModelInfo(name: "qwen3:8b"), OllamaProtocol.ModelInfo(name: "qwen3:4b")]

    func testASelectedInstalledModelIsReportedAsWorking() {
        let outcome = OllamaDiagnosis.summarize(version: "0.40.16", models: models, selected: "qwen3:8b", address: "192.168.1.50:11434")
        XCTAssertTrue(outcome.ok)
        XCTAssertTrue(outcome.message.contains("Conexión correcta"))
        XCTAssertFalse(outcome.message.contains("anterior a 0.9"))
    }

    func testAMissingModelListsWhatIsInstalledAndATagLessNameMatchesLatest() {
        let missing = OllamaDiagnosis.summarize(version: "0.40.16", models: models, selected: "qwen3:14b", address: "x:1")
        XCTAssertFalse(missing.ok)
        XCTAssertTrue(missing.message.contains("qwen3:8b, qwen3:4b") || missing.message.contains("qwen3:4b, qwen3:8b"))
        XCTAssertTrue(OllamaDiagnosis.has([OllamaProtocol.ModelInfo(name: "llama3.2:latest")], name: "llama3.2"))
    }

    func testNoModelsAndOldVersionsAreExplained() {
        XCTAssertTrue(OllamaDiagnosis.summarize(version: nil, models: [], selected: "qwen3:8b", address: "x:1").message.contains("ollama pull qwen3:8b"))
        let old = OllamaDiagnosis.summarize(version: "0.8.6", models: models, selected: "qwen3:8b", address: "x:1")
        XCTAssertTrue(old.ok)
        XCTAssertTrue(old.message.contains("anterior a 0.9"))
    }
}

/// El cerebro Ollama usa el motor de conversación y las herramientas de siempre, y nunca habla con proveedores externos.
final class OllamaBrainTests: XCTestCase {
    func testTheOllamaBrainIsLocalToYourNetworkNotACloudProvider() {
        let descriptor = ModelCatalog.ollamaDescriptor(model: "qwen3:8b")
        XCTAssertTrue(descriptor.isOllama)
        XCTAssertFalse(descriptor.isCloud, "No es un proveedor externo: no pasa por claves, cuotas ni presupuesto")
        XCTAssertTrue(descriptor.sendsTextOffDevice)
        XCTAssertTrue(descriptor.runsOnServer)
        XCTAssertFalse(descriptor.usesLocalWeights)
        XCTAssertFalse(descriptor.requiresDownload)
        XCTAssertTrue(descriptor.displayName.hasPrefix("Ollama — ThinkPad"))
        XCTAssertTrue(descriptor.emitsThinkTags, "Qwen3: se añade /no_think como refuerzo")
        XCTAssertFalse(ModelCatalog.ollamaDescriptor(model: "llama3.2:3b").emitsThinkTags)
        XCTAssertEqual(ModelCatalog.descriptor(id: ModelCatalog.ollamaID)?.id, ModelCatalog.ollamaID)
        XCTAssertFalse(ModelCatalog.all.contains { $0.isOllama }, "Se elige en su pantalla, como la nube")
    }

    func testTheCapabilityProfileIsTextOnlyAndNotCloud() {
        let profile = CapabilityMatrix.chatProfile(descriptor: ModelCatalog.ollamaDescriptor, cloud: .default)
        XCTAssertFalse(profile.isCloud)
        XCTAssertFalse(profile.capabilities.imageInput)
        XCTAssertNil(profile.providerID)
    }

    func testImagesNeverOfferAnExternalProviderWhenOllamaIsTheBrain() {
        let profile = CapabilityMatrix.chatProfile(descriptor: ModelCatalog.ollamaDescriptor, cloud: .default)
        let context = RoutingContext(current: profile, providersWithKey: [], online: true, askBeforeCloud: true, canOCRLocally: true)
        let decision = AttachmentRouter.decide(AttachmentSummary(imageNames: ["foto.jpg"]), context: context)
        guard case .cannot(let block) = decision else { return XCTFail("Un cerebro sin visión no recibe imágenes") }
        for alternative in block.alternatives {
            if case .useBrain = alternative.action { XCTFail("No se ofrece ningún proveedor externo") }
        }
        // Un documento de texto sí se lee: se envía solo al PC de tu red (el cerebro activo).
        if case .send(let plan) = AttachmentRouter.decide(AttachmentSummary(documentNames: ["nota.txt"]), context: context) {
            XCTAssertFalse(plan.brain.isCloud)
        } else {
            XCTFail("Un documento de texto se envía al cerebro activo")
        }
    }

    func testToolsAndTheirConfirmationsWorkExactlyAsWithAnyOtherBrain() async {
        let executor = RecordingExecutor()
        let confirmer = RecordingConfirmer(approve: true)
        let call = #"<tool>{"name":"run_shortcut","args":{"name":"Buenos días"}}</tool>"#
        let scripted = ScriptedEngine(script: [[call], ["Atajo ejecutado."]], descriptor: ModelCatalog.ollamaDescriptor)
        let engine = ConversationEngine(engine: scripted, memory: InMemoryMemoryStore(), executor: executor, confirmer: confirmer, config: ConversationConfig())
        let events = await collect(await engine.send("Ejecuta mi atajo Buenos días"))
        XCTAssertEqual(confirmer.requests.count, 1, "Una acción externa sigue pidiendo confirmación con Ollama")
        XCTAssertEqual(executor.calls.map(\.name), ["run_shortcut"], "La herramienta se ejecuta de verdad, no se simula")
        XCTAssertEqual(events.completedMessage?.text, "Atajo ejecutado.")
        XCTAssertEqual(events.completedMessage?.engineName, ModelCatalog.ollamaDescriptor.displayName)
    }

    func testADeclinedActionIsNotExecutedWithOllama() async {
        let executor = RecordingExecutor()
        let confirmer = RecordingConfirmer(approve: false)
        let call = #"<tool>{"name":"run_shortcut","args":{"name":"Buenos días"}}</tool>"#
        let scripted = ScriptedEngine(script: [[call], ["No lo ejecuté."]], descriptor: ModelCatalog.ollamaDescriptor)
        let engine = ConversationEngine(engine: scripted, memory: InMemoryMemoryStore(), executor: executor, confirmer: confirmer, config: ConversationConfig())
        _ = await collect(await engine.send("Ejecuta mi atajo Buenos días"))
        XCTAssertTrue(executor.calls.isEmpty)
    }

    func testTheTokenSaverAppliesToOllamaToKeepPromptsShortOnASlowPC() async {
        let scripted = ScriptedEngine(script: [["Hola."]], descriptor: ModelCatalog.ollamaDescriptor)
        let engine = ConversationEngine(engine: scripted, memory: InMemoryMemoryStore(), executor: RecordingExecutor(),
                                        confirmer: RecordingConfirmer(approve: true), config: ConversationConfig())
        _ = await collect(await engine.send("Hola Viernes, cuéntame algo"))
        let request = scripted.requests[0]
        XCTAssertFalse(request.system.contains("Calendario: para CAMBIAR"), "Prompt corto: no se repiten las guías que la petición no usa")
        XCTAssertEqual(request.outputBudget, RequestClass.simpleChat.outputBudget)
        XCTAssertTrue(request.system.contains("/no_think"))
    }
}
