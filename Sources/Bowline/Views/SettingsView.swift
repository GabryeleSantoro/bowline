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
    @AppStorage("restoreTabs") private var restoreTabs = true
    @AppStorage("recordLogs") private var recordLogs = false
    @Environment(\.colorScheme) private var colorScheme
    @State private var addingTheme = false
    @State private var editedTheme: CustomTheme?
    @State private var deletedTheme: CustomTheme?
    @AppStorage(OpenWithMemory.key) private var openWithApps = Data()

    var body: some View {
        Form {
            Section {
                Toggle("Reconnect automatically when a connection drops", isOn: $autoReconnect)
                Toggle("Reopen tabs from last time on launch", isOn: $restoreTabs)
                Toggle("Record session logs (encrypted, not for mosh)", isOn: $recordLogs)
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
                ForEach(CustomThemes.shared.list) { theme in
                    LabeledContent(theme.name) {
                        HStack {
                            Button("Edit…") { editedTheme = theme }
                            Button("Delete") { deletedTheme = theme }
                        }
                    }
                }
                Button("New Theme…") { addingTheme = true }
            } header: {
                Text("Theme")
            } footer: {
                Text("Your own themes appear in the menus above. Hosts and groups can pick their own theme in their editor.").foregroundStyle(.secondary)
            }
            Section {
                Toggle("Autocomplete suggestions (off lasts until quit)", isOn: Binding(get: { model.gate.isActive() },
                                                                  set: { $0 ? model.enableAutocomplete() : model.disableAutocomplete(for: nil) }))
                HStack {
                    Button("Off for this session") { model.disableAutocomplete(for: nil) }
                    Button("Off for a day") { model.disableAutocomplete(for: .seconds(86400)) }
                }
            } header: {
                Text("Command bar")
            } footer: {
                Text("Suggestions in the command bar (Command-semicolon) come from your per-host history and snippets.").foregroundStyle(.secondary)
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
        .sheet(isPresented: $addingTheme) {
            ThemeEditor(new: TerminalTheme.shown(host: nil, app: colorScheme == .dark ? darkTheme : lightTheme))
        }
        .sheet(item: $editedTheme) { ThemeEditor(editing: $0) }
        .confirmationDialog("Delete “\(deletedTheme?.name ?? "")”?", isPresented: Binding(get: { deletedTheme != nil }, set: { if !$0 { deletedTheme = nil } }),
                            presenting: deletedTheme) { theme in
            Button("Delete", role: .destructive) { CustomThemes.shared.delete(theme) }
        } message: { _ in
            Text("Hosts and groups that use it go back to the theme chosen in Settings.")
        }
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
            if settings.preset == .custom {
                TextField("Base URL", text: ai.baseURL, prompt: Text("https://example.com/v1"))
            } else {
                LabeledContent("Endpoint") { Text(settings.baseURL).foregroundStyle(.secondary).textSelection(.enabled) }
            }
            TextField("Model", text: ai.model, prompt: Text(modelHint(settings.preset)))
            SecureField("API key", text: Binding(get: { settings.apiKey ?? "" }, set: { ai.wrappedValue.apiKey = $0.isEmpty ? nil : $0 }),
                        prompt: Text(settings.preset.needsKey ? "Required" : "Optional"))
            if settings.apiKey != nil, let host = AISettings.host(settings.baseURL) {
                Text("Stored encrypted in your vault and sent only to \(host). Changing provider or host clears it.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Picker("Reasoning effort", selection: ai.reasoningEffort) {
                Text("Default").tag(ReasoningEffort?.none)
                ForEach(ReasoningEffort.allCases, id: \.self) { Text($0.rawValue.capitalized).tag(Optional($0)) }
            }
            TextField("Temperature", value: ai.temperature, format: .number, prompt: Text("Default (0 to 2)"))
            TextField("Max output tokens", value: ai.maxTokens, format: .number.grouping(.never), prompt: Text("Default"))
            if settings.preset == .openRouter {
                TextField("Preferred providers", text: Binding(get: { settings.providerOrder ?? "" },
                                                               set: { ai.wrappedValue.providerOrder = $0.isEmpty ? nil : $0 }),
                          prompt: Text("e.g. anthropic, openai"))
                Picker("Provider ranking", selection: ai.providerSort) {
                    Text("Default").tag(ProviderSort?.none)
                    ForEach(ProviderSort.allCases, id: \.self) { Text($0.rawValue.capitalized).tag(Optional($0)) }
                }
                Toggle("Only providers that don't store prompts", isOn: Binding(get: { settings.denyDataCollection ?? false },
                                                                               set: { ai.wrappedValue.denyDataCollection = $0 ? true : nil }))
            }
            Picker("Default mode", selection: ai.defaultMode) {
                ForEach(AIMode.allCases, id: \.self) { Text($0.title).tag($0) }
            }
            Text(modeHelp(settings.defaultMode)).font(.caption).foregroundStyle(.secondary)
            if let problem = aiProblem {
                Text(problem).foregroundStyle(.red)
            }
        } header: {
            Text("AI")
        } footer: {
            VStack(alignment: .leading, spacing: 4) {
                if model.loadError != nil { Text("Unavailable: the vault could not be opened.") }
                Text("The provider receives your prompts and the output of commands the AI runs. Local models (Ollama, LM Studio) keep it on this Mac.")
            }
            .foregroundStyle(.secondary)
        }
        .disabled(model.loadError != nil)
    }

    private func modelHint(_ p: AIPreset) -> String {
        switch p {
        case .openRouter: "e.g. anthropic/claude-sonnet-4.5"
        case .ollama: "e.g. llama3.1 (as shown by `ollama list`)"
        case .lmStudio: "The model loaded in LM Studio"
        case .custom: "As the provider names it"
        }
    }

    private func modeHelp(_ m: AIMode) -> String {
        switch m {
        case .ask: "Every command needs your approval before it runs."
        case .safe: "Commands that only list or show system facts run on their own. Reading files, and anything else, asks first."
        case .full: "Commands run without asking. Confirmed once per chat."
        }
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
            ThemeOptions(picked: selection.wrappedValue)
        }
    }
}
