import AppKit
import BowlineCore
import SwiftUI

extension AIPreset {
    var title: String {
        switch self {
        case .openRouter: "OpenRouter"
        case .ollama: "Ollama"
        case .lmStudio: "LM Studio"
        case .custom: "Custom"
        }
    }
}

extension AIMode {
    var title: String {
        switch self {
        case .ask: "Ask"
        case .safe: "Safe"
        case .full: "Full access"
        }
    }
}

/// A terminal's AI chat, floating over the lower part of its pane so the terminal never resizes.
/// Hidden tabs stay live (they only fade out), so no button here has a keyboard shortcut (only the modal Full access
/// alert does): a Return typed in a terminal must never approve anything.
struct AIChatCard: View {
    @Environment(AppModel.self) private var model
    let session: TerminalSession
    @State private var transcriptHeight: CGFloat = 1

    private var chat: AIChat { session.chat }
    /// A new chat is empty, but a command the old one left running still needs its Stop and Release.
    private var hasContent: Bool { !chat.items.isEmpty || session.aiRun != nil }

    var body: some View {
        GeometryReader { pane in
            // Too small for a transcript and an approval: the approval gets all of it, and scrolls.
            let small = pane.size.height < 260
            ZStack(alignment: .bottomTrailing) {
                Color.clear.allowsHitTesting(false)
                if small, let approval = chat.pendingApproval {
                    ScrollView { approvalCard(approval) }.modifier(CardChrome())
                } else if hasContent, !chat.hidden || chat.pendingApproval != nil {
                    card
                        .modifier(CardChrome())
                        .frame(maxHeight: small ? pane.size.height : pane.size.height * 0.6, alignment: .bottom)
                } else if hasContent {
                    Button { chat.hidden = false } label: {
                        Label("AI", systemImage: "sparkles")
                            .font(.callout.weight(.medium))
                            .padding(.horizontal, 10)
                            .padding(.vertical, 5)
                            .background(.regularMaterial, in: Capsule())
                            .overlay(Capsule().strokeBorder(.separator))
                            .contentShape(Capsule())
                    }
                        .buttonStyle(.plain)
                        .help("Show this terminal's AI chat")
                        .padding(8)
                }
            }
        }
        .overlay(alignment: .top) {
            if chat.mode == .full {
                Label("Full access: commands run without approval", systemImage: "exclamationmark.octagon.fill")
                    .font(.caption.weight(.semibold))
                    .lineLimit(1)
                    .foregroundStyle(.white)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 3)
                    .background(.red)
                    .allowsHitTesting(false)
            }
        }
        // The setter does nothing: the two buttons answer, so dismissing can't race the confirmation.
        .alert("Full access on \(model.aiLabel(session))?", isPresented: Binding(get: { chat.confirmingFull }, set: { _ in })) {
            Button("Enable Full Access", role: .destructive) { chat.confirmFull() }
            Button("Cancel", role: .cancel) { chat.cancelFull() }
                .keyboardShortcut(.defaultAction)
        } message: {
            Text("Every command the AI writes runs in this terminal without asking you first. A new chat or another terminal asks again.")
        }
    }

    private var card: some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                Label("AI", systemImage: "sparkles").font(.headline)
                Spacer()
                if chat.busy {
                    Button("Stop") { model.aiStop(session) }.help("Stop the AI; a command it is running gets Ctrl-C")
                }
                Button("New Chat") { chat.newChat(defaultMode: model.vault.ai?.defaultMode ?? .ask) }
                Button("Hide") { chat.hidden = true }.disabled(chat.pendingApproval != nil)
            }
            .controlSize(.small)
            .padding(.horizontal, 12)
            .padding(.vertical, 7)
            Divider()
            transcript
            statusStrip
            if let approval = chat.pendingApproval { approvalCard(approval).layoutPriority(1) }
        }
    }

    private func approvalCard(_ approval: AIChat.PendingApproval) -> some View {
        ApprovalCard(approval: approval, target: model.aiLabel(session)).id(approval.id)
    }

    private var transcript: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 10) {
                    ForEach(chat.items) { ChatRow(item: $0).id($0.id) }
                }
                .padding(12)
                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { transcriptHeight = $0 }
            }
            .defaultScrollAnchor(.bottom)  // at the end on opening, and when the pane is resized
            .frame(maxHeight: transcriptHeight)  // a short chat covers little of the terminal
            // Model-written Markdown links: only web pages open.
            .environment(\.openURL, OpenURLAction { ["http", "https"].contains($0.scheme?.lowercased() ?? "") ? .systemAction : .discarded })
            // A new entry, the last one growing (streamed text), or an approval taking room.
            .onChange(of: chat.items.last?.id) { scrollToBottom(proxy) }
            .onChange(of: chat.items.last?.kind) { scrollToBottom(proxy) }
            .onChange(of: chat.pendingApproval?.id) { scrollToBottom(proxy) }
        }
    }

    private func scrollToBottom(_ proxy: ScrollViewProxy) {
        if let id = chat.items.last?.id { proxy.scrollTo(id, anchor: .bottom) }
    }

    /// The AI command in the terminal that hasn't finished: running now, or left running by a timeout or Stop.
    @ViewBuilder private var statusStrip: some View {
        if let run = session.aiRun {
            Divider()
            HStack(spacing: 8) {
                if chat.busy {
                    ProgressView().controlSize(.small)
                    Text("Running: \(Text(run.command).font(.system(.callout, design: .monospaced)))")
                        .lineLimit(1).truncationMode(.middle)
                    Spacer(minLength: 0)
                } else {
                    Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                    Text(run.interrupted
                        ? "Interrupted, but the terminal hasn't shown its prompt yet. Release it once it has."
                        : "A previous command may still be running in the terminal: \(Text(run.command).font(.system(.callout, design: .monospaced)))")
                        .lineLimit(2).truncationMode(.middle)
                    Spacer(minLength: 8)
                    if !run.interrupted {
                        Button("Stop") { model.aiStop(session) }.help("Send Ctrl-C to that command")
                    }
                    Button("Release") { model.aiReleaseTerminal(session) }.help("The terminal is free again: let the AI type there")
                }
            }
            .font(.callout)
            .controlSize(.small)
            .padding(.horizontal, 12)
            .padding(.vertical, 6)
            .background(Color.primary.opacity(0.04))
        }
    }
}

private struct CardChrome: ViewModifier {
    func body(content: Content) -> some View {
        content
            .background(.regularMaterial)
            .clipShape(RoundedRectangle(cornerRadius: 12))
            .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(.separator))
            .shadow(color: .black.opacity(0.25), radius: 12, y: 4)
            .padding(8)
    }
}

private struct ChatRow: View {
    let item: ChatItem

    var body: some View {
        switch item.kind {
        case let .user(text):
            Text(text)
                .textSelection(.enabled)
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
                .background(Color.accentColor.opacity(0.16), in: RoundedRectangle(cornerRadius: 12))
                .frame(maxWidth: .infinity, alignment: .trailing)
                .padding(.leading, 40)
        case let .assistant(text):
            Text(Self.markdown(text))
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
        case let .command(command, outcome):
            CommandCard(command: command, outcome: outcome)
        case let .notice(text):
            Label(text, systemImage: "info.circle")
                .font(.callout)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .textSelection(.enabled)
                .frame(maxWidth: .infinity)
        }
    }

    /// Inline Markdown (bold, code, links); block syntax stays as typed.
    private static func markdown(_ text: String) -> AttributedString {
        (try? AttributedString(markdown: text, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace)))
            ?? AttributedString(text)
    }
}

private struct CommandCard: View {
    let command: String
    let outcome: CommandOutcome
    @State private var expanded = false

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text("$").foregroundStyle(.secondary)
                Text(command)
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                status.font(.caption)
            }
            .font(.system(.callout, design: .monospaced))
            .padding(10)
            Divider()
            if outcome.output.isEmpty {
                note("No output", outcome)
            } else {
                Button { expanded.toggle() } label: {
                    HStack(spacing: 6) {
                        Image(systemName: "chevron.right")
                            .rotationEffect(.degrees(expanded ? 90 : 0))
                        note(lineCount(outcome.output), outcome)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                if expanded {
                    ScrollView {
                        Text(outcome.output)
                            .font(.system(.caption, design: .monospaced))
                            .textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(10)
                    }
                    .frame(maxHeight: 260)
                    .fixedSize(horizontal: false, vertical: true)
                    .background(Color.primary.opacity(0.03))
                }
            }
        }
        .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 8))
        .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(.separator))
    }

    @ViewBuilder private var status: some View {
        if outcome.timedOut {
            Text("still running").foregroundStyle(.orange)
        } else if let code = outcome.exitCode {
            Text("exit \(code)").foregroundStyle(code == 0 ? Color.secondary : .red)
        }
    }

    private func note(_ text: String, _ outcome: CommandOutcome) -> some View {
        let extra = [outcome.truncated ? "truncated: the model saw only the last part" : nil,
                     outcome.timedOut ? "no result before the timeout" : nil].compactMap { $0 }
        return Text(([text] + extra).joined(separator: " · "))
            .font(.caption)
            .foregroundStyle(.secondary)
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func lineCount(_ output: String) -> String {
        let n = output.split(separator: "\n", omittingEmptySubsequences: false).count
        return n == 1 ? "1 line of output" : "\(n) lines of output"
    }
}

/// The loop waits on this. Run sends the shown text, or the edit; no keyboard shortcut and no submit on the edit field,
/// so nothing runs by accident.
private struct ApprovalCard: View {
    @Environment(AppModel.self) private var model
    let approval: AIChat.PendingApproval
    let target: String
    @FocusState private var focused: Bool
    @State private var editing = false
    @State private var edited = ""

    private var command: String {
        editing ? edited.trimmingCharacters(in: .whitespacesAndNewlines) : approval.command
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Label("Run this command in \(target)?", systemImage: "terminal")
                .font(.headline)
            if editing {
                TextField("Command", text: $edited, axis: .vertical)
                    .lineLimit(1...6)
                    .textFieldStyle(.roundedBorder)
                    .font(.system(.body, design: .monospaced))
                    .focused($focused)
                    // Neither runs nor adds a newline (the policy rejects those), but confirms an input method's text.
                    .onKeyPress(.return) {
                        (NSApp.keyWindow?.firstResponder as? NSTextView)?.hasMarkedText() == true ? .ignored : .handled
                    }
            } else {
                // All of it, however long: what runs must be what was read. Scrolls past 200 pt so the buttons stay put.
                ScrollView {
                    Text(approval.command)
                        .font(.system(.body, design: .monospaced))
                        .textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(8)
                }
                .frame(maxHeight: 200)
                .fixedSize(horizontal: false, vertical: true)
                .background(Color.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 6))
            }
            HStack {
                Spacer()
                Button("Deny") { approval.reply(.deny) }
                Button(editing ? "Undo Edit" : "Edit") {
                    edited = approval.command
                    editing.toggle()
                    focused = editing
                }
                Button("Run") { approval.reply(.run(command)) }
                    .buttonStyle(.borderedProminent)
                    .disabled(command.isEmpty)
            }
        }
        .padding(12)
        .background(Color.orange.opacity(0.08), in: RoundedRectangle(cornerRadius: 10))
        .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(Color.orange.opacity(0.5)))
        .padding(8)
        // A hidden tab's field would keep the keyboard.
        .onChange(of: model.selection) { focused = false }
    }
}
