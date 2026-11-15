import BowlineCore
import SwiftUI

struct SettingsView: View {
    @Environment(AppModel.self) private var model
    @AppStorage("localShell") private var localShell = ""
    @AppStorage("fontSize") private var fontSize = 13.0
    @AppStorage("fontFamily") private var fontFamily = ""
    @AppStorage("darkTheme") private var darkTheme = TerminalTheme.defaultDark
    @AppStorage("lightTheme") private var lightTheme = TerminalTheme.defaultLight
    @AppStorage("cursorStyle") private var cursorStyle = "block"
    @AppStorage("cursorBlink") private var cursorBlink = true
    @AppStorage("optionAsMeta") private var optionAsMeta = false
    @AppStorage("autoReconnect") private var autoReconnect = true
    @AppStorage(OpenWithMemory.key) private var openWithApps = Data()

    var body: some View {
        Form {
            Section {
                Toggle("Reconnect automatically when a connection drops", isOn: $autoReconnect)
            } header: {
                Text("Connection")
            } footer: {
                Text("Retries SSH sessions for about two minutes. Mosh sessions survive drops on their own.").foregroundStyle(.secondary)
            }
            Section("Terminal") {
                TextField("Local shell", text: $localShell,
                          prompt: Text(ProcessInfo.processInfo.environment["SHELL"] ?? "/bin/zsh"))
                Picker("Font", selection: $fontFamily) {
                    Text("SF Mono").tag("")
                    ForEach(monospacedFamilies, id: \.self) { Text($0).tag($0) }
                }
                Stepper("Font size: \(Int(fontSize)) pt", value: $fontSize, in: 9...36)
                Picker("Cursor", selection: $cursorStyle) {
                    Text("Block").tag("block")
                    Text("Bar").tag("bar")
                    Text("Underline").tag("underline")
                }
                Toggle("Blinking cursor", isOn: $cursorBlink)
                Toggle("Use Option as Meta key", isOn: $optionAsMeta)
            }
            Section {
                themePicker("Dark appearance", $darkTheme)
                themePicker("Light appearance", $lightTheme)
            } header: {
                Text("Theme")
            } footer: {
                Text("Hosts and groups can pick their own theme in their editor.").foregroundStyle(.secondary)
            }
            aiSection
            Section {
                let apps = OpenWithMemory.decode(openWithApps)
                if apps.isEmpty { Text("Every file opens in its default app.").foregroundStyle(.secondary) }
                ForEach(apps.keys.sorted(), id: \.self) { ext in
                    LabeledContent(".\(ext)") {
                        HStack {
                            Text(FileManager.default.displayName(atPath: apps[ext] ?? ""))
                            Button("Remove") {
                                var left = apps
                                left[ext] = nil
                                openWithApps = OpenWithMemory.encode(left)
                            }
                        }
                    }
                }
            } header: {
                Text("SFTP")
            } footer: {
                Text("To add one, right-click a file in the SFTP tab, choose Open With…, and tick “Always open”.")
                    .foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
        .frame(width: 460)
        .padding()
    }

    /// Writes through on every change, so a field left alone (the stored key) is never overwritten.
    private var ai: Binding<AISettings> {
        Binding(get: { model.vault.ai ?? AISettings() }, set: { model.aiSaveSettings($0) })
    }

    private var aiSection: some View {
        let settings = ai.wrappedValue
        return Section {
            Picker("Provider", selection: Binding(get: { settings.preset }, set: { preset in
                var s = ai.wrappedValue
                s.preset = preset
                if preset != .custom { s.baseURL = preset.baseURL }
                ai.wrappedValue = s
            })) {
                ForEach(AIPreset.allCases, id: \.self) { Text($0.title).tag($0) }
            }
            TextField("Base URL", text: ai.baseURL, prompt: Text("https://example.com/v1"))
            TextField("Model", text: ai.model, prompt: Text("As the provider names it"))
            SecureField("API key", text: Binding(get: { settings.apiKey ?? "" }, set: { ai.wrappedValue.apiKey = $0.isEmpty ? nil : $0 }),
                        prompt: Text(settings.preset == .openRouter ? "Required" : settings.preset == .custom ? "Optional" : "Optional for local models"))
            if settings.apiKey != nil, let host = AISettings.host(settings.baseURL) {
                Text("Key is sent to \(host). Changing the provider or host clears it.").font(.caption).foregroundStyle(.secondary)
            }
            Picker("Default mode", selection: ai.defaultMode) {
                ForEach(AIMode.allCases, id: \.self) { Text($0.title).tag($0) }
            }
            if let problem = aiProblem {
                Text(problem).foregroundStyle(.red)
            }
        } header: {
            Text("AI")
        } footer: {
            VStack(alignment: .leading, spacing: 4) {
                if model.loadError != nil { Text("Unavailable: the vault could not be opened.") }
                if settings.defaultMode == .full { Text("Full access is still confirmed for each chat, naming its terminal.") }
                Text("OpenRouter and other hosted providers receive your prompts and the output of commands the AI runs.")
            }
            .foregroundStyle(.secondary)
        }
        .disabled(model.loadError != nil)
    }

    /// Only once something was saved, so an untouched section stays quiet.
    private var aiProblem: String? {
        guard let s = model.vault.ai else { return nil }
        do {
            _ = try s.endpoint()
        } catch ConfigError.invalid(field: "model") {
            return "Enter a model name."
        } catch {
            return "The base URL must use https, or http on this Mac (localhost)."
        }
        return s.preset.needsKey && (s.apiKey ?? "").trimmingCharacters(in: .whitespaces).isEmpty ? "OpenRouter needs an API key." : nil
    }

    private func themePicker(_ title: String, _ selection: Binding<String>) -> some View {
        Picker(title, selection: selection) {
            ForEach(TerminalTheme.all) { Text($0.name).tag($0.name) }
        }
    }
}
