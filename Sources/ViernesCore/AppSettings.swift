import Foundation

public struct VoiceSettings: Codable, Equatable, Sendable {
    /// `nil` = elegir automáticamente la mejor voz española disponible.
    public var voiceIdentifier: String?
    /// 0.0…1.0 en la escala de AVSpeechUtterance (0.5 = velocidad por defecto del sistema).
    public var rate: Float
    public var volume: Float
    public var pitch: Float               // 0.5…2.0
    /// Multiplicador de las pausas entre frases (0 = sin pausas).
    public var pauseScale: Double
    public var speakResponses: Bool
    /// Voz neuronal en la nube (opcional; ausente en ajustes guardados por versiones anteriores).
    public var elevenLabs: ElevenLabsSettings?

    public static let `default` = VoiceSettings(voiceIdentifier: nil, rate: 0.5, volume: 1.0, pitch: 0.95, pauseScale: 1.0, speakResponses: true)

    public init(voiceIdentifier: String?, rate: Float, volume: Float, pitch: Float, pauseScale: Double, speakResponses: Bool,
                elevenLabs: ElevenLabsSettings? = nil) {
        self.elevenLabs = elevenLabs
        self.voiceIdentifier = voiceIdentifier
        self.rate = rate
        self.volume = volume
        self.pitch = pitch
        self.pauseScale = pauseScale
        self.speakResponses = speakResponses
    }

    public func sanitized() -> VoiceSettings {
        var copy = self
        copy.rate = min(max(rate, 0.3), 0.65)
        copy.volume = min(max(volume, 0), 1)
        copy.pitch = min(max(pitch, 0.5), 2)
        copy.pauseScale = min(max(pauseScale, 0), 3)
        copy.elevenLabs = elevenLabs?.sanitized()
        return copy
    }
}

public struct AppSettings: Codable, Equatable, Sendable {
    public var selectedModelID: String?
    public var claude: ClaudeBridgeConfig
    public var voice: VoiceSettings
    public var memory: MemoryPolicy
    public var transcriptRetention: TranscriptRetention
    /// Escucha activa por palabra "Viernes" SOLO con la app en primer plano. Apagada por defecto.
    public var wakeWordEnabled: Bool
    /// Tras responder, vuelve a escuchar sola (conversación manos libres). Apagado por defecto.
    public var continuousConversation: Bool
    public var recognitionLocale: String
    /// Permite que el dictado use los servidores de Apple si el idioma no está disponible en el dispositivo.
    /// Apagado por defecto: sin esto, el audio NUNCA sale del teléfono.
    public var allowServerRecognition: Bool
    public var requireBiometricsForMemory: Bool
    public var reducedEffects: Bool
    public var hapticsEnabled: Bool
    public var onboardingCompleted: Bool
    /// Cerebro en la nube. Opcional a propósito: los ajustes guardados por versiones anteriores no lo tienen y deben seguir leyéndose.
    public var cloud: CloudBrainSettings?
    /// Permisos de lectura que el usuario debe activar expresamente. Opcionales por la misma razón que `cloud`.
    public var calendarRead: Bool?
    public var contactsRead: Bool?
    /// Dictado: revisión, glosario, correcciones aprendidas y transcripción en la nube. Opcional por la misma razón que `cloud`.
    public var speech: SpeechSettings?
    /// Adjuntos: confirmación antes de enviarlos a la nube y modelo de visión por proveedor. Opcional por la misma razón que `cloud`.
    public var attachments: AttachmentSettings?
    /// Perfil: identidad de la asistente, personalidad, idioma, región, autonomía y herramientas apagadas. Opcional por la misma razón que `cloud`.
    public var profile: ProfileSettings?
    /// Consumo: presupuesto mensual, proveedores autorizados/de pago y tarifas. Opcional por la misma razón que `cloud`.
    public var usage: UsageSettings?
    /// Investigación web (búsqueda y lectura de páginas): apagada por defecto. Opcional por la misma razón que `cloud`.
    public var web: WebResearchSettings?
    /// Compañero de Windows (opcional): dónde está y la huella de su certificado. El token va en el Llavero.
    public var companion: CompanionSettings?
    /// Enrutador de inteligencia (qué proveedor y modelo para cada tipo de petición). Apagado por defecto: sin él se usa el cerebro elegido.
    public var routing: RoutingSettings?
    /// Ahorro de tokens con cerebros en la nube. `nil` = encendido.
    public var tokenSaver: Bool?
    /// Ollama en la red local (dirección, puerto, modelo). Opcional por la misma razón que `cloud`.
    public var ollama: OllamaSettings?

    public var routingSettings: RoutingSettings { routing ?? .default }
    public var tokenSaverEnabled: Bool { tokenSaver ?? true }
    public var calendarReadEnabled: Bool { calendarRead ?? false }
    public var contactsReadEnabled: Bool { contactsRead ?? false }
    public var speechSettings: SpeechSettings { speech ?? .default }

    public static let `default` = AppSettings(
        selectedModelID: nil, claude: ClaudeBridgeConfig(), voice: .default, memory: .default,
        transcriptRetention: .days7, wakeWordEnabled: false, continuousConversation: false,
        recognitionLocale: "es-CO", allowServerRecognition: false, requireBiometricsForMemory: false,
        reducedEffects: false, hapticsEnabled: true, onboardingCompleted: false
    )

    public init(selectedModelID: String?, claude: ClaudeBridgeConfig, voice: VoiceSettings, memory: MemoryPolicy,
                transcriptRetention: TranscriptRetention, wakeWordEnabled: Bool, continuousConversation: Bool,
                recognitionLocale: String, allowServerRecognition: Bool, requireBiometricsForMemory: Bool,
                reducedEffects: Bool, hapticsEnabled: Bool, onboardingCompleted: Bool, cloud: CloudBrainSettings? = nil,
                calendarRead: Bool? = nil, contactsRead: Bool? = nil) {
        self.cloud = cloud
        self.calendarRead = calendarRead
        self.contactsRead = contactsRead
        self.allowServerRecognition = allowServerRecognition
        self.selectedModelID = selectedModelID
        self.claude = claude
        self.voice = voice
        self.memory = memory
        self.transcriptRetention = transcriptRetention
        self.wakeWordEnabled = wakeWordEnabled
        self.continuousConversation = continuousConversation
        self.recognitionLocale = recognitionLocale
        self.requireBiometricsForMemory = requireBiometricsForMemory
        self.reducedEffects = reducedEffects
        self.hapticsEnabled = hapticsEnabled
        self.onboardingCompleted = onboardingCompleted
    }

    public func sanitized() -> AppSettings {
        var copy = self
        copy.voice = voice.sanitized()
        if let id = selectedModelID, ModelCatalog.descriptor(id: id) == nil { copy.selectedModelID = nil }
        copy.cloud = cloud?.sanitized()
        copy.speech = speech?.sanitized()
        copy.attachments = attachments?.sanitized()
        copy.profile = profile?.sanitized()
        copy.usage = usage?.sanitized()
        copy.routing = routing?.sanitized()
        copy.ollama = ollama?.sanitized()
        if let companion = companion,
           !(CompanionAddress.validate(host: companion.host, port: companion.port) && CompanionFingerprint.normalize(companion.fingerprint) != nil) {
            copy.companion = nil     // un dato inválido (o una dirección que no es de la red local) no se conserva
        }
        if claude.shortcutName.trimmingCharacters(in: .whitespaces).isEmpty { copy.claude.shortcutName = ClaudeBridgeConfig().shortcutName }
        return copy
    }
}
