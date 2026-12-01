import Foundation
import ViernesCore

/// Cerebro Ollama: un modelo (p. ej. Qwen3 8B) que corre en un PC de tu red local y el iPhone usa por Wi-Fi con `/api/chat` y
/// streaming NDJSON. Sin clave ni proveedor externo: el texto solo viaja hasta tu PC (HTTP en la red local; ver OLLAMA.md).
/// Las herramientas usan el protocolo de texto de siempre (`<tool>{…}</tool>`), no las llamadas nativas de Ollama.
final class OllamaEngine: LanguageModelEngine, EngineStatusReporting, @unchecked Sendable {
    let descriptor: ModelDescriptor
    private let settings: OllamaSettings
    private let session: URLSession
    /// Avisos de espera para la pantalla (p. ej. mientras Ollama carga el modelo). `nil` = ya no hay espera.
    var onStatus: (@Sendable (String?) -> Void)?

    /// `session` solo se inyecta en las pruebas (sin red real).
    init(descriptor: ModelDescriptor, settings: OllamaSettings, session: URLSession? = nil) {
        self.descriptor = descriptor
        self.settings = settings.sanitized()
        if let session = session {
            self.session = session
        } else {
            let configuration = URLSessionConfiguration.ephemeral          // sin caché ni cookies en disco
            // Tiempo MÁXIMO sin recibir datos: cargar el modelo y leer el prompt en un PC sin GPU puede tardar decenas de segundos.
            configuration.timeoutIntervalForRequest = 300
            configuration.timeoutIntervalForResource = 1_800
            configuration.waitsForConnectivity = false
            self.session = URLSession(configuration: configuration)
        }
    }

    private var addressProblem: String? {
        guard let problem = OllamaAddress.problem(host: settings.host, port: settings.port) else { return nil }
        return OllamaAddress.message(for: problem)
    }

    func availability() async -> EngineAvailability {
        if let problem = addressProblem { return .unavailable(reason: problem + " Ajustes › Ollama — ThinkPad.") }
        return .ready
    }

    func prepare(progress: @escaping @Sendable (Double) -> Void) async throws {
        if let problem = addressProblem { throw EngineError.notReady(problem) }
        progress(1)
    }

    func unload() async {}

    func generate(_ request: GenerationRequest) -> AsyncThrowingStream<String, Error> {
        AsyncThrowingStream { continuation in
            let task = Task {
                do {
                    try await self.run(request, continuation: continuation)
                    continuation.finish()
                } catch is CancellationError {
                    continuation.finish(throwing: EngineError.cancelled)
                } catch let error as EngineError {
                    continuation.finish(throwing: error)
                } catch let error as URLError {
                    if error.code == .cancelled {
                        continuation.finish(throwing: EngineError.cancelled)
                    } else {
                        continuation.finish(throwing: EngineError.generationFailed(OllamaProtocol.connectionMessage(code: error.code, address: self.settings.address)))
                    }
                } catch {
                    continuation.finish(throwing: EngineError.generationFailed(error.localizedDescription))
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    private func makeRequest(_ request: GenerationRequest, url: URL, think: Bool?) throws -> URLRequest {
        var urlRequest = URLRequest(url: url)
        urlRequest.httpMethod = "POST"
        urlRequest.setValue("application/json", forHTTPHeaderField: "Content-Type")
        // El modelo no «piensa» en segundo plano (think: false), así que no hace falta el margen extra de la nube.
        let maxTokens: Int = request.outputBudget ?? max(request.maxTokens, 1_024)
        urlRequest.httpBody = try OllamaProtocol.requestBody(
            model: settings.model, system: request.system, turns: request.turns, maxTokens: maxTokens,
            temperature: request.temperature, contextTokens: settings.contextTokens, think: think)
        return urlRequest
    }

    private func run(_ request: GenerationRequest, continuation: AsyncThrowingStream<String, Error>.Continuation) async throws {
        if let problem = addressProblem { throw EngineError.notReady(problem) }
        guard let url = settings.url(path: "/api/chat") else { throw EngineError.notReady("Dirección de Ollama no válida.") }

        var think: Bool? = settings.disableThinking ? false : nil
        var attempt = 0
        while true {
            let urlRequest = try makeRequest(request, url: url, think: think)
            let (bytes, response) = try await session.bytes(for: urlRequest)
            guard let http = response as? HTTPURLResponse else { throw EngineError.generationFailed("Respuesta no válida de Ollama.") }
            if (200..<300).contains(http.statusCode) {
                try await consume(bytes, continuation: continuation)
                return
            }
            var data = Data()
            for try await byte in bytes {
                data.append(byte)
                if data.count >= 4_000 { break }
            }
            let body: String = String(data: data, encoding: .utf8) ?? ""
            // Un modelo (o una versión de Ollama) que no admite `think` lo rechaza: se reintenta UNA vez sin ese campo.
            if think != nil, attempt == 0, OllamaProtocol.isThinkUnsupported(status: http.statusCode, body: body) {
                think = nil
                attempt += 1
                continue
            }
            let detail: String? = OllamaProtocol.detail(fromBody: body)
            throw EngineError.generationFailed(OllamaProtocol.errorMessage(status: http.statusCode, detail: detail, model: settings.model, address: settings.address))
        }
    }

    private func consume(_ bytes: URLSession.AsyncBytes, continuation: AsyncThrowingStream<String, Error>.Continuation) async throws {
        var yielded = false
        var finished = false
        // Si el primer texto tarda (el modelo se está cargando o leyendo el prompt), se dice en vez de parecer colgado.
        let waitNote = Task { [weak self] in
            try await Task.sleep(nanoseconds: 6_000_000_000)
            self?.onStatus?("Ollama está cargando el modelo o leyendo la conversación en el ThinkPad…")
        }
        defer {
            waitNote.cancel()
            onStatus?(nil)
        }
        for try await line in bytes.lines {
            switch OllamaProtocol.parseStreamLine(line) {
            case .delta(let text):
                if !yielded {
                    yielded = true
                    waitNote.cancel()
                    onStatus?(nil)
                }
                continuation.yield(text)
            case .done(let finish):
                finished = true
                if !yielded, finish.reason == "length" {
                    throw EngineError.generationFailed("El modelo agotó su espacio de respuesta antes de escribir. Inténtalo de nuevo con un mensaje más corto.")
                }
            case .error(let message):
                let text: String = OllamaProtocol.errorMessage(status: 500, detail: message, model: settings.model, address: settings.address)
                throw EngineError.generationFailed(text)
            case .ignore:
                continue
            }
            if finished { break }
        }
        if !finished {
            throw EngineError.generationFailed("La respuesta de Ollama quedó incompleta: se cortó la conexión con el ThinkPad (¿se suspendió o salió de la red Wi-Fi?).")
        }
    }
}

/// «Probar conexión»: pregunta de verdad al servidor su versión y sus modelos (`/api/version`, `/api/tags`).
enum OllamaConnectionTester {
    struct Report {
        let ok: Bool
        let message: String
        var models: [OllamaProtocol.ModelInfo] = []
    }

    private static func makeSession() -> URLSession {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 6          // un PC apagado se nota enseguida
        configuration.waitsForConnectivity = false
        return URLSession(configuration: configuration)
    }

    static func test(_ raw: OllamaSettings, session: URLSession? = nil) async -> Report {
        // Se valida lo que escribió el usuario ANTES de sanear: sanear borra un host no local y se perdería el motivo (localhost…).
        if let problem = OllamaAddress.problem(host: raw.host, port: raw.port) {
            return Report(ok: false, message: OllamaAddress.message(for: problem))
        }
        let settings = raw.sanitized()
        guard let versionURL = settings.url(path: "/api/version"), let tagsURL = settings.url(path: "/api/tags") else {
            return Report(ok: false, message: "Dirección de Ollama no válida.")
        }
        let session = session ?? makeSession()
        do {
            let (versionData, versionResponse) = try await session.data(from: versionURL)
            guard let versionHTTP = versionResponse as? HTTPURLResponse, (200..<300).contains(versionHTTP.statusCode) else {
                return Report(ok: false, message: OllamaProtocol.errorMessage(status: (versionResponse as? HTTPURLResponse)?.statusCode ?? 0, detail: nil, model: settings.model, address: settings.address))
            }
            let version = OllamaProtocol.parseVersion(versionData)
            let (tagsData, tagsResponse) = try await session.data(from: tagsURL)
            guard let tagsHTTP = tagsResponse as? HTTPURLResponse, (200..<300).contains(tagsHTTP.statusCode) else {
                return Report(ok: false, message: OllamaProtocol.errorMessage(status: (tagsResponse as? HTTPURLResponse)?.statusCode ?? 0, detail: nil, model: settings.model, address: settings.address))
            }
            let models = OllamaProtocol.parseTags(tagsData)
            let outcome = OllamaDiagnosis.summarize(version: version, models: models, selected: settings.model, address: settings.address)
            return Report(ok: outcome.ok, message: outcome.message, models: models)
        } catch let error as URLError {
            return Report(ok: false, message: OllamaProtocol.connectionMessage(code: error.code, address: settings.address))
        } catch {
            return Report(ok: false, message: error.localizedDescription)
        }
    }

    /// Pide a Ollama que cargue el modelo y lo mantenga en memoria 30 minutos, para que la primera respuesta no espere la carga.
    /// No bloquea nada y no avisa si falla (el error real se muestra al conversar).
    static func preload(_ raw: OllamaSettings, session: URLSession? = nil) async {
        let settings = raw.sanitized()
        guard let url = settings.url(path: "/api/generate") else { return }
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.timeoutInterval = 120
        let body: [String: Any] = ["model": settings.model, "keep_alive": "30m", "stream": false]
        request.httpBody = try? JSONSerialization.data(withJSONObject: body)
        var chosen = session
        if chosen == nil {
            let configuration = URLSessionConfiguration.ephemeral
            configuration.timeoutIntervalForRequest = 120         // cargar el modelo puede tardar
            chosen = URLSession(configuration: configuration)
        }
        _ = try? await chosen?.data(for: request)
    }
}
