import Foundation

/// Ollama en tu red local (p. ej. Qwen3 en el ThinkPad). La API de Ollama NO tiene autenticación y va por HTTP, así que Viernes
/// solo acepta direcciones de la red privada (nunca localhost, que en el iPhone es el propio iPhone, ni direcciones públicas).
/// No hay claves ni proveedores externos: el texto de la conversación solo viaja hasta tu PC.
public struct OllamaSettings: Codable, Equatable, Sendable {
    public static let defaultPort = 11_434
    public static let defaultModel = "qwen3:8b"
    public static let contextChoices = [4_096, 8_192, 16_384]

    public var host: String
    public var port: Int
    public var model: String
    /// Ventana de contexto que se pide a Ollama (`num_ctx`). Su valor por defecto es pequeño y recortaría en silencio el prompt de Viernes.
    public var contextTokens: Int
    /// Envía `think: false`: Qwen3 contesta sin su razonamiento interno (más rápido y sin texto de pensamiento).
    public var disableThinking: Bool

    public static let `default` = OllamaSettings(host: "", port: defaultPort, model: defaultModel)

    public init(host: String, port: Int = OllamaSettings.defaultPort, model: String = OllamaSettings.defaultModel,
                contextTokens: Int = 8_192, disableThinking: Bool = true) {
        self.host = host
        self.port = port
        self.model = model
        self.contextTokens = contextTokens
        self.disableThinking = disableThinking
    }

    /// Hay una dirección de red local válida guardada.
    public var isConfigured: Bool { OllamaAddress.problem(host: host, port: port) == nil }
    public var address: String { "\(host):\(port)" }

    /// `http://host:puerto/ruta` (sin cadena de consulta). `nil` si la dirección no es válida.
    public func url(path: String) -> URL? {
        guard isConfigured else { return nil }
        var components = URLComponents()
        components.scheme = "http"
        components.host = host
        components.port = port
        components.path = path.hasPrefix("/") ? path : "/" + path
        return components.url
    }

    public func sanitized() -> OllamaSettings {
        var copy = self
        let split = OllamaAddress.split(host)
        copy.host = split.host
        if let embedded = split.port { copy.port = embedded }
        // Una dirección que no es de la red local no se conserva: nunca se enviaría texto a ella.
        if OllamaAddress.problem(host: copy.host, port: copy.port) != nil {
            copy.host = ""
            if !(1...65_535).contains(copy.port) { copy.port = OllamaSettings.defaultPort }
        }
        let cleaned = model.trimmingCharacters(in: .whitespacesAndNewlines)
        copy.model = OllamaProtocol.isValidModelName(cleaned) ? cleaned : OllamaSettings.defaultModel
        copy.contextTokens = min(max(contextTokens, 2_048), 32_768)
        return copy
    }
}

extension AppSettings {
    /// Configuración efectiva del cerebro Ollama (el campo guardado es opcional para no invalidar ajustes antiguos).
    public var ollamaBrain: OllamaSettings { ollama ?? .default }
}

/// Validación de la dirección del servidor Ollama.
public enum OllamaAddress {
    public enum Problem: Equatable, Sendable {
        case empty, loopback, notLocal, badPort
    }

    /// Separa «http://192.168.1.50:11434/» en host y puerto (por si el usuario pega la dirección completa).
    public static func split(_ raw: String) -> (host: String, port: Int?) {
        var text = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        for scheme in ["http://", "https://"] where text.hasPrefix(scheme) { text = String(text.dropFirst(scheme.count)) }
        if let slash = text.firstIndex(of: "/") { text = String(text[..<slash]) }
        let pieces = text.split(separator: ":", omittingEmptySubsequences: false).map(String.init)
        if pieces.count == 2, let port = Int(pieces[1]), !pieces[0].isEmpty { return (pieces[0], port) }
        return (text, nil)
    }

    public static func isLoopback(_ host: String) -> Bool {
        let value = host.trimmingCharacters(in: .whitespaces).lowercased()
        return value == "localhost" || value.hasPrefix("127.") || value == "0.0.0.0" || value == "::1" || value == "[::1]"
    }

    public static func problem(host raw: String, port: Int) -> Problem? {
        let host = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if host.isEmpty { return .empty }
        if isLoopback(host) { return .loopback }
        guard CompanionAddress.isLocal(host: host) else { return .notLocal }
        guard (1...65_535).contains(port) else { return .badPort }
        return nil
    }

    public static func validate(host: String, port: Int) -> Bool { problem(host: host, port: port) == nil }

    public static func message(for problem: Problem) -> String {
        switch problem {
        case .empty:
            return "Escribe la dirección IP del ThinkPad en tu red Wi-Fi (p. ej. 192.168.1.50)."
        case .loopback:
            return "«localhost» y 127.0.0.1 en el iPhone son el propio iPhone, no el ThinkPad. Usa la IP del ThinkPad (ipconfig en Windows, p. ej. 192.168.1.50)."
        case .notLocal:
            return "Solo se aceptan direcciones de tu red local (10.x, 172.16–31.x, 192.168.x, 169.254.x, nombres «.local» o el nombre del equipo). Ollama no tiene contraseña y no debe quedar expuesto a internet."
        case .badPort:
            return "El puerto debe estar entre 1 y 65535 (Ollama usa 11434 por defecto)."
        }
    }
}

/// Formato de la API de Ollama (`/api/chat` con flujo NDJSON, `/api/tags`, `/api/version`) y sus errores. Puro y comprobable.
public enum OllamaProtocol {
    public enum StreamChunk: Equatable, Sendable {
        case delta(String)
        case done(Finish)
        /// Error que Ollama envía DENTRO del flujo (por ejemplo, sin memoria al cargar el modelo).
        case error(String)
        case ignore
    }

    public struct Finish: Equatable, Sendable {
        public var reason: String?
        public var promptTokens: Int?
        public var outputTokens: Int?
        public init(reason: String? = nil, promptTokens: Int? = nil, outputTokens: Int? = nil) {
            self.reason = reason
            self.promptTokens = promptTokens
            self.outputTokens = outputTokens
        }
    }

    /// Nombres como `qwen3:8b`, `library/qwen3:8b` o `hf.co/usuario/modelo:Q4_K_M`.
    public static func isValidModelName(_ name: String) -> Bool {
        guard !name.isEmpty, name.count <= 100 else { return false }
        let punctuation: Set<Character> = [".", "-", "_", ":", "/"]
        for character in name {
            let isLetterOrDigit: Bool = character.isASCII && (character.isLetter || character.isNumber)
            if !isLetterOrDigit && !punctuation.contains(character) { return false }
        }
        return true
    }

    /// Cuerpo de `POST /api/chat`. `think: nil` no envía el campo (servidores sin esa función).
    public static func requestBody(model: String, system: String, turns: [ChatTurn], maxTokens: Int, temperature: Double,
                                   contextTokens: Int, think: Bool?, keepAlive: String = "30m") throws -> Data {
        var messages: [[String: Any]] = [["role": "system", "content": system]]
        for turn in turns {
            messages.append(["role": turn.role == .user ? "user" : "assistant", "content": turn.content])
        }
        var options: [String: Any] = ["num_ctx": contextTokens, "num_predict": maxTokens, "temperature": temperature]
        if model.lowercased().contains("qwen3") {
            // Valores que recomienda Qwen para el modo sin razonamiento.
            options["top_p"] = 0.8
            options["top_k"] = 20
        }
        var body: [String: Any] = ["model": model, "messages": messages, "stream": true, "keep_alive": keepAlive, "options": options]
        if let think = think { body["think"] = think }
        return try JSONSerialization.data(withJSONObject: body, options: [.sortedKeys])
    }

    /// Interpreta una línea del flujo (un objeto JSON por línea). El campo `thinking` (razonamiento) nunca se muestra.
    public static func parseStreamLine(_ line: String) -> StreamChunk {
        let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, let data = trimmed.data(using: .utf8),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return .ignore }
        if let error = object["error"] as? String, !error.isEmpty { return .error(String(error.prefix(300))) }
        if (object["done"] as? Bool) == true {
            return .done(Finish(reason: object["done_reason"] as? String, promptTokens: object["prompt_eval_count"] as? Int,
                                outputTokens: object["eval_count"] as? Int))
        }
        if let message = object["message"] as? [String: Any], let content = message["content"] as? String, !content.isEmpty {
            return .delta(content)
        }
        return .ignore
    }

    // MARK: Modelos y versión

    public struct ModelInfo: Equatable, Sendable, Identifiable {
        public var name: String
        public var sizeBytes: Int?
        public var parameterSize: String?
        public var quantization: String?
        /// `nil` = el servidor no informa capacidades (versiones antiguas).
        public var supportsThinking: Bool?
        public var id: String { name }

        public var summary: String {
            let size = sizeBytes.map { String(format: "%.1f GB", Double($0) / 1_073_741_824) }
            return [parameterSize, quantization, size].compactMap { $0 }.joined(separator: " · ")
        }
    }

    /// Modelos de conversación de `GET /api/tags` (se omiten los de solo embeddings).
    public static func parseTags(_ data: Data) -> [ModelInfo] {
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let list = object["models"] as? [[String: Any]] else { return [] }
        var result: [ModelInfo] = []
        for entry in list {
            guard let name = (entry["name"] as? String) ?? (entry["model"] as? String), !name.isEmpty else { continue }
            let capabilities = entry["capabilities"] as? [String]
            if let capabilities = capabilities, !capabilities.contains("completion") { continue }
            if capabilities == nil, name.lowercased().contains("embed") { continue }
            let details = entry["details"] as? [String: Any]
            result.append(ModelInfo(name: name, sizeBytes: entry["size"] as? Int, parameterSize: details?["parameter_size"] as? String,
                                    quantization: details?["quantization_level"] as? String,
                                    supportsThinking: capabilities.map { $0.contains("thinking") }))
        }
        return result.sorted { $0.name < $1.name }
    }

    public static func parseVersion(_ data: Data) -> String? {
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let version = object["version"] as? String, !version.isEmpty else { return nil }
        return String(version.prefix(40))
    }

    /// `think` existe desde Ollama 0.9.0. En versiones anteriores se ignora y Qwen3 escribe su razonamiento entre `<think>`
    /// (Viernes lo retira igualmente, pero tarda más).
    public static func supportsThinkParameter(version: String) -> Bool {
        var numbers: [Int] = []
        for piece in version.split(whereSeparator: { !$0.isNumber }) {
            if let value = Int(piece) { numbers.append(value) }
            if numbers.count == 3 { break }
        }
        guard numbers.count >= 2 else { return true }
        return numbers[0] > 0 || numbers[1] >= 9
    }

    // MARK: Errores

    /// Texto del campo `error` de una respuesta `{"error":"…"}`.
    public static func detail(fromBody body: String) -> String? {
        guard let data = body.data(using: .utf8), let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let message = object["error"] as? String else { return nil }
        let cleaned = message.trimmingCharacters(in: .whitespacesAndNewlines)
        return cleaned.isEmpty ? nil : String(cleaned.prefix(300))
    }

    /// El servidor rechazó `think` (modelo sin razonamiento o versión que no lo conoce): se reintenta sin ese campo.
    public static func isThinkUnsupported(status: Int, body: String) -> Bool {
        guard status == 400 else { return false }
        let text = (detail(fromBody: body) ?? body).lowercased()
        return text.contains("think")
    }

    public static func errorMessage(status: Int, detail: String?, model: String, address: String) -> String {
        let text = (detail ?? "").lowercased()
        switch status {
        case 404:
            if text.contains("not found") || text.contains("model") {
                return "Ollama no tiene el modelo «\(model)». En el ThinkPad ejecuta «ollama pull \(model)» o elige otro de la lista en «Probar conexión»."
            }
            return "\(address) respondió, pero no parece ser Ollama (error 404). Revisa la dirección y el puerto."
        case 403:
            return "Ollama rechazó el acceso (error 403). Revisa OLLAMA_ORIGINS y el firewall del ThinkPad."
        case 400:
            return "Ollama rechazó la petición" + (detail.map { ": \($0)" } ?? " (error 400).")
        case 503:
            return "Ollama está ocupado atendiendo otras peticiones. Inténtalo en un momento."
        case 500...599:
            if text.contains("memory") {
                return "Al ThinkPad no le alcanza la memoria para cargar «\(model)»: \(detail ?? ""). Cierra programas, usa un modelo más pequeño (p. ej. qwen3:4b) o baja el contexto en Ajustes › Ollama."
            }
            return "Ollama falló en el ThinkPad (error \(status))" + (detail.map { ": \($0)" } ?? ".")
        default:
            return "Ollama respondió con error \(status)" + (detail.map { ": \($0)" } ?? ".")
        }
    }

    /// Mensaje en español cuando no hay respuesta del servidor (PC apagado, suspendido, otra red, firewall…).
    public static func connectionMessage(code: URLError.Code, address: String) -> String {
        switch code {
        case .cannotConnectToHost, .networkConnectionLost:
            return "No pude conectar con Ollama en \(address). ¿Está encendido el ThinkPad, con Ollama abierto y en la misma red Wi-Fi? Si lo está, revisa que OLLAMA_HOST permita la red local y que el firewall deje pasar ese puerto (ver OLLAMA.md)."
        case .timedOut:
            return "El ThinkPad (\(address)) no respondió a tiempo. Puede estar apagado, suspendido o en otra red. Si Ollama estaba cargando el modelo, inténtalo de nuevo en un momento."
        case .cannotFindHost, .dnsLookupFailed:
            return "No encuentro ese equipo en tu red. Usa la dirección IP del ThinkPad (p. ej. 192.168.1.50) en vez de su nombre."
        case .notConnectedToInternet, .dataNotAllowed, .internationalRoamingOff:
            return "El iPhone no tiene acceso a la red local. Conéctalo al mismo Wi-Fi del ThinkPad y revisa Ajustes › Privacidad y seguridad › Red local › Viernes."
        case .appTransportSecurityRequiresSecureConnection:
            return "iOS bloqueó la conexión HTTP a \(address). Usa una dirección IP de tu red local."
        case .cancelled:
            return "Generación cancelada."
        default:
            return "Error de red al hablar con Ollama (\(address)). Revisa que el ThinkPad esté encendido y en tu Wi-Fi."
        }
    }
}

/// Resultado de «Probar conexión»: mensaje en español a partir de lo que Ollama dijo de verdad.
public enum OllamaDiagnosis {
    public struct Outcome: Equatable, Sendable {
        public var ok: Bool
        public var message: String
        public init(ok: Bool, message: String) {
            self.ok = ok
            self.message = message
        }
    }

    public static func has(_ models: [OllamaProtocol.ModelInfo], name: String) -> Bool {
        models.contains { $0.name == name || $0.name == name + ":latest" }
    }

    public static func summarize(version: String?, models: [OllamaProtocol.ModelInfo], selected: String, address: String) -> Outcome {
        let versionText = version.map { " (Ollama \($0))" } ?? ""
        let oldVersion = version.map { !OllamaProtocol.supportsThinkParameter(version: $0) } ?? false
        if models.isEmpty {
            return Outcome(ok: false, message: "Ollama responde en \(address)\(versionText), pero no tiene modelos de conversación. En el ThinkPad ejecuta «ollama pull \(selected)».")
        }
        guard has(models, name: selected) else {
            let names = models.prefix(8).map(\.name).joined(separator: ", ")
            return Outcome(ok: false, message: "Ollama responde en \(address)\(versionText), pero no tiene el modelo «\(selected)». Disponibles: \(names). Toca uno para elegirlo.")
        }
        var text = "Conexión correcta con Ollama en \(address)\(versionText). El modelo «\(selected)» está disponible (\(models.count) en total)."
        if oldVersion {
            text += " Esta versión es anterior a 0.9: no admite «think: false», así que Qwen3 puede tardar más (Viernes oculta su razonamiento). Actualiza Ollama."
        }
        return Outcome(ok: true, message: text)
    }
}
