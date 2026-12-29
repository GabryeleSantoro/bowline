import AppKit
import BowlineCore
import SwiftUI

/// The command bar's AI mode: writes to the focused terminal's chat.
struct AIBar: View {
    @Environment(AppModel.self) private var model
    @Bindable var chat: AIChat
    let session: TerminalSession
    let palette: BarPalette
    @FocusState private var focused: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    init(session: TerminalSession, palette: BarPalette) {
        self.palette = palette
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
                Label("Vault unavailable", systemImage: "lock.trianglebadge.exclamationmark").foregroundStyle(Color(hex: palette.secondary))
                Spacer()
            } else if !model.aiConfigured {
                Label("Set up an AI provider to use this", systemImage: "sparkles").foregroundStyle(Color(hex: palette.secondary))
                Spacer()
                SettingsLink { Text("Open Settings…") }
            } else {
                // Holds the bar's height; the composer grows upward over the terminal, which must not resize while typing.
                Color.clear.overlay(alignment: .bottom) { composer }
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

    /// One surface: status glyph, field, mode, send. The controls stay on the last line as the field grows.
    private var composer: some View {
        HStack(alignment: .bottom, spacing: 8) {
            Image(systemName: "sparkles")
                .foregroundStyle(Color(hex: chat.busy || focused ? palette.accent : palette.secondary))
                .symbolEffect(.pulse, isActive: chat.busy && !reduceMotion)
                .frame(height: BarField.controlHeight)
                .accessibilityHidden(true)
            field
                .padding(.vertical, 3)
                .frame(minHeight: BarField.controlHeight)
            modeMenu
            actionButton
        }
        .modifier(BarField(palette: palette, focused: focused, danger: chat.mode == .full) { focused = true })
    }

    private var modeMenu: some View {
        Menu {
            Picker("Mode", selection: Binding(get: { chat.mode }, set: { chat.selectMode($0) })) {
                ForEach(AIMode.allCases, id: \.self) { Text($0.title).tag($0) }
            }
            .pickerStyle(.inline)
            .labelsHidden()
        } label: {
            BarMenuLabel(palette: palette, title: chat.mode.title, icon: modeIcon, danger: chat.mode == .full)
        }
        .barMenu()
        .disabled(!running)
        // Rebuilt when the confirmation opens or closes: a Full that wasn't confirmed must not stay shown.
        .id(chat.confirmingFull)
        .accessibilityLabel("Mode: \(chat.mode.title)")
        .help("Ask: every command waits for you. Safe: commands that only list or show system facts run on their own; reading files asks. The output of every command that runs goes to the model provider. Full access: nothing asks.")
    }

    private var modeIcon: String {
        switch chat.mode {
        case .ask: "hand.raised"
        case .safe: "checkmark.shield"
        case .full: "exclamationmark.octagon.fill"
        }
    }

    @ViewBuilder private var actionButton: some View {
        if chat.busy {
            Button { model.aiStop(session) } label: { Image(systemName: "stop.fill").font(.system(size: 9, weight: .bold)) }
                .buttonStyle(BarButton(palette: palette, fill: palette.text, glyph: palette.field))
                .accessibilityLabel("Stop")
                .help("Stop the AI; a command it is running gets Ctrl-C")
        } else {
            Button(action: send) { Image(systemName: "arrow.up").font(.system(size: 11, weight: .bold)) }
                .buttonStyle(BarButton(palette: palette, fill: palette.accent, glyph: palette.onAccent))
                .disabled(!canSend)
                .accessibilityLabel("Send")
                .help("Return sends, Shift-Return starts a new line")
        }
    }

    private var field: some View {
        TextField("Ask the AI on \(model.aiLabel(session))", text: $chat.draft, axis: .vertical)
            .textFieldStyle(.plain)
            .fontDesign(palette.shape == .bare ? .monospaced : nil)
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
    }

    private func send() {
        guard canSend else { return }
        let text = chat.draft
        chat.draft = ""
        chat.hidden = false
        model.aiSend(text, in: session)
    }
}
