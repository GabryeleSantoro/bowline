import AppKit
import BowlineCore
import SwiftUI

/// The command bar's AI mode: writes to the focused terminal's chat.
struct AIBar: View {
    @Environment(AppModel.self) private var model
    @Bindable var chat: AIChat
    let session: TerminalSession
    @FocusState private var focused: Bool

    init(session: TerminalSession) {
        self.session = session
        chat = session.chat
    }

    /// An input method (Japanese, dead keys) has unconfirmed text in the field.
    private var composing: Bool { (NSApp.keyWindow?.firstResponder as? NSTextView)?.hasMarkedText() == true }
    private var running: Bool { session.state == .running }
    private var canSend: Bool {
        running && !chat.busy && !chat.draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    var body: some View {
        HStack(spacing: 8) {
            if model.loadError != nil {
                Text("Vault unavailable").foregroundStyle(.secondary)
                Spacer()
            } else if !model.aiConfigured {
                Text("Set up an AI provider to use this").foregroundStyle(.secondary)
                Spacer()
                SettingsLink { Text("Open Settings…") }
            } else {
                Picker("Mode", selection: Binding(get: { chat.mode }, set: { chat.selectMode($0) })) {
                    ForEach(AIMode.allCases, id: \.self) { Text($0.title).tag($0) }
                }
                .labelsHidden()
                .fixedSize()
                .disabled(!running)
                // Rebuilt when the confirmation opens or closes: a Full that wasn't confirmed must not stay shown.
                .id(chat.confirmingFull)
                .help("Ask: every command waits for you. Safe: read-only commands run on their own, and their output goes to the model provider. Full access: nothing asks.")
                // Holds the bar's height; the field grows upward over the terminal, which must not resize while typing.
                Color.clear.overlay(alignment: .bottom) { field }
                if chat.busy {
                    Button("Stop") { model.aiStop(session) }.help("Stop the AI; a command it is running gets Ctrl-C")
                } else {
                    Button("Send", action: send)
                        .buttonStyle(.borderedProminent)
                        .disabled(!canSend)
                        .help("Return sends, Shift-Return starts a new line")
                }
            }
        }
        .onAppear { focused = true }
        .onDisappear { model.aiBarFocused = false }
        .onChange(of: model.barFocusRequest) { focused = true }
        .onChange(of: focused) { model.aiBarFocused = focused }
        // This terminal's chat was turned to (or its terminal reconnected, or a provider was set up): the default mode applies, once.
        .onChange(of: running && model.aiConfigured ? session.id : nil, initial: true) {
            if running, model.aiConfigured { chat.open(defaultMode: model.vault.ai?.defaultMode ?? .ask) }
        }
    }

    private var field: some View {
        TextField("Ask the AI on \(model.aiLabel(session))", text: $chat.draft, axis: .vertical)
            .textFieldStyle(.plain)
            .lineLimit(1...(model.aiApprovalShowing ? 1 : 6))  // grown, it would cover the approval's buttons
            .focused($focused)
            .onKeyPress(.return, phases: .down) { press in
                // Return confirming an input method's marked text isn't a send.
                if composing { return .ignored }
                if press.modifiers.contains(.shift) || press.modifiers.contains(.option) {
                    NSApp.sendAction(#selector(NSResponder.insertNewlineIgnoringFieldEditor(_:)), to: nil, from: nil)
                } else {
                    send()
                }
                return .handled
            }
            .onKeyPress(.escape) {
                if composing { return .ignored }  // Escape cancels the marked text
                model.showCommandBar = false  // gives the pane focus back
                return .handled
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 4)
            .fixedSize(horizontal: false, vertical: true)
            .background(Color(nsColor: .textBackgroundColor), in: RoundedRectangle(cornerRadius: 6))
            .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(.separator))
            .padding(.bottom, 5)
    }

    private func send() {
        guard canSend else { return }
        let text = chat.draft
        chat.draft = ""
        chat.hidden = false
        model.aiSend(text, in: session)
    }
}
