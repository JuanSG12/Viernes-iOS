import SwiftUI
import ViernesCore

/// «Ollama — ThinkPad»: usar un modelo (Qwen3 8B) que corre en tu PC por la red Wi-Fi, sin cuotas ni proveedores externos.
struct OllamaView: View {
    @EnvironmentObject var model: AppModel
    @State private var host = ""
    @State private var portText = String(OllamaSettings.defaultPort)
    @State private var modelName = OllamaSettings.defaultModel
    @State private var contextTokens = 8_192
    @State private var disableThinking = true
    @State private var testing = false
    @State private var report: OllamaConnectionTester.Report?
    @State private var formError: String?

    private var saved: OllamaSettings { model.settings.ollamaBrain }

    var body: some View {
        List {
            Section {
                Text("Usa un modelo que corre en tu PC con Ollama (p. ej. Qwen3 8B) desde el iPhone, por tu Wi-Fi. No consume las cuotas de Groq, OpenAI ni Gemini.")
                    .font(.footnote).foregroundStyle(Theme.textSecondary)
                Label("Lo que escribas o dictes viaja solo por tu red local hasta tu PC, por HTTP sin cifrar: úsalo en un Wi-Fi de confianza. No se envía nada a proveedores externos ni se guarda ninguna clave.", systemImage: "lock.shield")
                    .font(.caption).foregroundStyle(Theme.amber)
            }
            .listRowBackground(Color.clear)

            Section {
                TextField("IP del ThinkPad (p. ej. 192.168.1.50)", text: $host)
                    .keyboardType(.numbersAndPunctuation).textInputAutocapitalization(.never).autocorrectionDisabled()
                    .accessibilityIdentifier("ollama-host")
                TextField("Puerto", text: $portText)
                    .keyboardType(.numberPad)
                    .accessibilityIdentifier("ollama-port")
                Button(testing ? "Probando…" : "Guardar y probar conexión") { saveAndTest() }
                    .buttonStyle(ChromeButtonStyle())
                    .disabled(testing)
                    .accessibilityIdentifier("ollama-test")
                if let formError {
                    Text(formError).font(.caption).foregroundStyle(Theme.alert).accessibilityIdentifier("ollama-error")
                }
                if let report {
                    Label(report.message, systemImage: report.ok ? "checkmark.circle" : "exclamationmark.triangle")
                        .font(.caption).foregroundStyle(report.ok ? Theme.accent : Theme.alert)
                        .accessibilityIdentifier("ollama-status")
                }
            } header: { Text("Servidor") } footer: {
                Text("No uses «localhost»: en el iPhone es el propio iPhone. Usa la IP que muestra «ipconfig» en el ThinkPad.")
            }
            .listRowBackground(Theme.carbon.opacity(0.5))

            Section("Modelo") {
                TextField("Nombre del modelo", text: $modelName)
                    .textInputAutocapitalization(.never).autocorrectionDisabled()
                    .accessibilityIdentifier("ollama-model")
                if let report, !report.models.isEmpty {
                    ForEach(report.models) { info in
                        Button { choose(info.name) } label: {
                            HStack {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(info.name).font(.footnote.monospaced()).foregroundStyle(Theme.textPrimary)
                                    if !info.summary.isEmpty { Text(info.summary).font(.caption2).foregroundStyle(Theme.textSecondary) }
                                }
                                Spacer()
                                if info.name == modelName { Image(systemName: "checkmark").foregroundStyle(Theme.accent) }
                            }
                        }
                    }
                }
                Toggle("Sin razonamiento (think: false)", isOn: $disableThinking)
                    .tint(Theme.accent)
                    .accessibilityIdentifier("ollama-think")
                Text("Qwen3 responde directo, sin su razonamiento interno: más rápido. Se desactiva solo si el modelo no lo admite.")
                    .font(.caption2).foregroundStyle(Theme.textSecondary)
                Picker("Contexto", selection: $contextTokens) {
                    ForEach(OllamaSettings.contextChoices, id: \.self) { Text("\($0 / 1024) K").tag($0) }
                }
                .pickerStyle(.segmented)
                .accessibilityIdentifier("ollama-context")
                Text("Cuántos tokens recuerda Ollama por conversación. Más contexto usa más memoria del ThinkPad; con menos de 8 K el prompt de Viernes puede recortarse.")
                    .font(.caption2).foregroundStyle(Theme.textSecondary)
            }
            .listRowBackground(Theme.carbon.opacity(0.5))

            Section {
                if model.activeModel.isOllama {
                    Label("Viernes está usando Ollama como cerebro", systemImage: "desktopcomputer").foregroundStyle(Theme.accent)
                    Button("Volver al modelo local") {
                        Task { await model.activateModel(id: "qwen3-1.7b-4bit") }
                    }.buttonStyle(ChromeButtonStyle(tint: Theme.amber))
                } else {
                    Button("Usar Ollama — ThinkPad como cerebro") { activate() }
                        .buttonStyle(ChromeButtonStyle())
                        .accessibilityIdentifier("ollama-activate")
                }
            } footer: {
                Text("Con Ollama activo, Viernes no usa proveedores en la nube: ni el enrutador, ni el cambio automático, ni el modelo de visión de Groq o Gemini para imágenes.")
            }
            .listRowBackground(Theme.carbon.opacity(0.5))

            Section {
                Text("En el ThinkPad (PowerShell como administrador):").font(.caption).foregroundStyle(Theme.textPrimary)
                Text("setx OLLAMA_HOST 0.0.0.0:11434 /M\nNew-NetFirewallRule -DisplayName \"Ollama LAN\" -Direction Inbound -Protocol TCP -LocalPort 11434 -Action Allow -Profile Private -RemoteAddress LocalSubnet")
                    .font(.caption2.monospaced()).foregroundStyle(Theme.textSecondary).textSelection(.enabled)
                Text("Luego reinicia Ollama. El Wi-Fi del ThinkPad debe estar como red «Privada». No abras ese puerto en el router: Ollama no tiene contraseña. Más detalles en OLLAMA.md.")
                    .font(.caption2).foregroundStyle(Theme.textSecondary)
            } header: { Text("Preparar el ThinkPad") }
            .listRowBackground(Theme.carbon.opacity(0.5))
        }
        .chromeList()
        .navigationTitle("Ollama — ThinkPad")
        .navigationBarTitleDisplayMode(.inline)
        .onAppear(perform: load)
    }

    private func load() {
        let current = saved
        host = current.host
        portText = String(current.port)
        modelName = current.model
        contextTokens = current.contextTokens
        disableThinking = current.disableThinking
    }

    /// Valida y guarda lo escrito. `nil` (con el motivo a la vista) si algo no es válido: nada se guarda a medias.
    @discardableResult
    private func save() -> OllamaSettings? {
        let split = OllamaAddress.split(host)
        let typedPort = Int(portText.trimmingCharacters(in: .whitespaces))
        let port: Int = split.port ?? typedPort ?? OllamaSettings.defaultPort
        let name = modelName.trimmingCharacters(in: .whitespacesAndNewlines)
        if let problem = OllamaAddress.problem(host: split.host, port: port) {
            formError = OllamaAddress.message(for: problem)
            return nil
        }
        guard OllamaProtocol.isValidModelName(name) else {
            formError = "Ese nombre de modelo no es válido. Usa el de «ollama list», p. ej. qwen3:8b."
            return nil
        }
        formError = nil
        let candidate = OllamaSettings(host: split.host, port: port, model: name, contextTokens: contextTokens, disableThinking: disableThinking)
        model.settings.ollama = candidate.sanitized()
        host = split.host
        portText = String(port)
        return model.settings.ollamaBrain
    }

    private func saveAndTest() {
        guard let settings = save() else { return }
        testing = true
        report = nil
        Task {
            let result = await OllamaConnectionTester.test(settings)
            await MainActor.run {
                report = result
                testing = false
            }
        }
    }

    private func choose(_ name: String) {
        modelName = name
        guard let settings = save() else { return }
        report = OllamaConnectionTester.Report(ok: true, message: "Modelo elegido: «\(settings.model)».", models: report?.models ?? [])
    }

    private func activate() {
        guard let settings = save() else { return }
        Task {
            await model.activateModel(id: ModelCatalog.ollamaID)
            // Pide a Ollama que cargue el modelo ya, para que la primera respuesta no espere la carga.
            await OllamaConnectionTester.preload(settings)
        }
    }
}
