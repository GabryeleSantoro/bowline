import BowlineCore
import SwiftUI

struct AISettingsPane: View {
    @Environment(AppModel.self) private var model
    @State private var tuning = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    /// Writes through on every change, so a field left alone (the stored key) is never overwritten.
    private var ai: Binding<AISettings> {
        Binding(get: { model.vault.ai ?? AISettings() }, set: { model.aiSaveSettings($0) })
    }

    var body: some View {
        let settings = ai.wrappedValue
        Form {
            if model.loadError != nil {
                Label("Unavailable: the vault could not be opened.", systemImage: "lock.trianglebadge.exclamationmark")
            }
            Section {
                HStack(spacing: 10) {
                    ForEach(AIPreset.allCases, id: \.self) { preset in
                        ChoiceTile(title: preset.title, note: note(preset), selected: settings.preset == preset) {
                            Image(systemName: icon(preset)).font(.system(size: 20)).foregroundStyle(.tint)
                        } action: {
                            guard preset != ai.wrappedValue.preset else { return }
                            var s = ai.wrappedValue
                            s.preset = preset
                            if preset != .custom { s.baseURL = preset.baseURL }
                            ai.wrappedValue = s
                        }
                        .help(preset.baseURL)
                    }
                }
                if settings.preset == .custom {
                    TextField("Base URL", text: ai.baseURL, prompt: Text("https://example.com/v1"))
                }
                TextField("Model", text: ai.model, prompt: Text(modelHint(settings.preset)))
                SecureField("API key", text: Binding(get: { settings.apiKey ?? "" }, set: { ai.wrappedValue.apiKey = $0.isEmpty ? nil : $0 }),
                            prompt: Text(settings.preset.needsKey ? "Required" : "Optional"))
                if settings.preset == .openRouter {
                    Toggle("Only providers that don't store prompts", isOn: Binding(get: { settings.denyDataCollection ?? false },
                                                                                   set: { ai.wrappedValue.denyDataCollection = $0 ? true : nil }))
                }
                if let problem = aiProblem {
                    Label(problem, systemImage: "exclamationmark.triangle.fill").foregroundStyle(.red)
                }
            } header: {
                Text("Provider")
            } footer: {
                VStack(alignment: .leading, spacing: 5) {
                    if settings.apiKey != nil, let host = AISettings.host(settings.baseURL) {
                        Label("Key encrypted in your vault, sent only to \(host). Changing provider or host clears it.", systemImage: "lock.fill")
                    }
                    Label("The provider receives your prompts and the output of commands the AI runs.", systemImage: "paperplane.fill")
                }
                .font(.caption)
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            Section("New chats start in") {
                HStack(spacing: 10) {
                    ForEach(AIMode.allCases, id: \.self) { mode in
                        ChoiceTile(title: mode.title, note: note(mode), selected: settings.defaultMode == mode) {
                            Image(systemName: icon(mode)).font(.system(size: 20))
                                .foregroundStyle(mode == .full ? AnyShapeStyle(.orange) : AnyShapeStyle(.tint))  // a warning, not decoration
                        } action: { ai.wrappedValue.defaultMode = mode }
                        .help(help(mode))
                    }
                }
            }
            Section {
                // Not a DisclosureGroup: with an icon label it squeezes its rows together.
                Button { withAnimation(reduceMotion ? nil : .easeOut(duration: 0.2)) { tuning.toggle() } } label: {
                    HStack {
                        SettingLabel("Model tuning", "Effort, temperature, length and routing", icon: "slider.horizontal.3")
                        Spacer()
                        Image(systemName: "chevron.right").fontWeight(.semibold).foregroundStyle(.secondary)
                            .rotationEffect(.degrees(tuning ? 90 : 0)).accessibilityHidden(true)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityValue(tuning ? "Expanded" : "Collapsed")
                if tuning {
                    Picker("Reasoning effort", selection: ai.reasoningEffort) {
                        Text("Default").tag(ReasoningEffort?.none)
                        ForEach(ReasoningEffort.allCases, id: \.self) { Text($0.rawValue.capitalized).tag(Optional($0)) }
                    }
                    .pickerStyle(.segmented)
                    LabeledContent("Temperature") {
                        if let temperature = settings.temperature {
                            HStack(spacing: 8) {
                                Text("Precise").font(.caption).foregroundStyle(.secondary)
                                Slider(value: Binding(get: { temperature }, set: { ai.wrappedValue.temperature = ($0 * 10).rounded() / 10 }), in: 0...2)
                                    .labelsHidden().frame(width: 130).accessibilityLabel("Temperature")
                                Text("Varied").font(.caption).foregroundStyle(.secondary)
                                Text(temperature, format: .number.precision(.fractionLength(1...2))).monospacedDigit().frame(width: 34, alignment: .trailing)
                                Button("Use default", systemImage: "arrow.uturn.backward") { ai.wrappedValue.temperature = nil }
                                    .labelStyle(.iconOnly).buttonStyle(.borderless).help("Use the model's default")
                            }
                        } else {
                            HStack(spacing: 8) {
                                Text("Default").foregroundStyle(.secondary)
                                Button("Set…") { ai.wrappedValue.temperature = 1 }
                            }
                        }
                    }
                    TextField("Max output tokens", value: ai.maxTokens, format: .number.grouping(.never), prompt: Text("Default"))
                    if settings.preset == .openRouter {
                        Picker("Provider ranking", selection: ai.providerSort) {
                            Text("Default").tag(ProviderSort?.none)
                            ForEach(ProviderSort.allCases, id: \.self) { Text($0.rawValue.capitalized).tag(Optional($0)) }
                        }
                        .pickerStyle(.segmented)
                        TextField("Preferred providers", text: Binding(get: { settings.providerOrder ?? "" },
                                                                       set: { ai.wrappedValue.providerOrder = $0.isEmpty ? nil : $0 }),
                                  prompt: Text("e.g. anthropic, openai"))
                    }
                }
            }
        }
        .formStyle(.grouped)
        .disabled(model.loadError != nil)
    }

    private func icon(_ p: AIPreset) -> String {
        switch p {
        case .openRouter: "cloud"
        case .ollama: "desktopcomputer"
        case .lmStudio: "laptopcomputer"
        case .custom: "link"
        }
    }

    private func note(_ p: AIPreset) -> String {
        switch p {
        case .openRouter: "Cloud models"
        case .ollama, .lmStudio: "On this Mac"
        case .custom: "Your own URL"
        }
    }

    private func icon(_ m: AIMode) -> String {
        switch m {
        case .ask: "hand.raised"
        case .safe: "checkmark.shield"
        case .full: "bolt"
        }
    }

    private func note(_ m: AIMode) -> String {
        switch m {
        case .ask: "You approve every command"
        case .safe: "Asks, except for simple listings"
        case .full: "Runs without asking"
        }
    }

    private func help(_ m: AIMode) -> String {
        switch m {
        case .ask: "Every command needs your approval before it runs."
        case .safe: "Commands that only list or show system facts run on their own. Reading files, and anything else, asks first."
        case .full: "Commands run without asking. Confirmed once per chat."
        }
    }

    private func modelHint(_ p: AIPreset) -> String {
        switch p {
        case .openRouter: "e.g. anthropic/claude-sonnet-4.5"
        case .ollama: "e.g. llama3.1 (as shown by `ollama list`)"
        case .lmStudio: "The model loaded in LM Studio"
        case .custom: "As the provider names it"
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
}
