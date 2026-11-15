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

/// The AI tab: a chat whose agent types commands into one terminal, the target.
/// Hidden tabs stay live (they only fade out), so no button here has a keyboard shortcut (only the modal Full access
/// alert does): a Return typed in a terminal must never approve or send anything.
struct AIView: View {
    @Environment(AppModel.self) private var model
    @State private var draft = ""
    enum Focus { case input, edit }
    @FocusState private var focus: Focus?

    private var configured: Bool {
        !(model.vault.ai?.model.trimmingCharacters(in: .whitespaces).isEmpty ?? true)
    }

    private var targetLabel: String { model.aiTarget.map(model.aiLabel) ?? "the terminal" }

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider()
            if let error = model.loadError {
                ContentUnavailableView("AI Unavailable", systemImage: "lock.trianglebadge.exclamationmark",
                                       description: Text(error))
            } else if !configured && !model.ai.busy {  // emptied mid-send: keep Stop and the card reachable
                ContentUnavailableView {
                    Label("Configure a provider in Settings", systemImage: "sparkles")
                } description: {
                    Text("Pick OpenRouter, a local model (Ollama, LM Studio) or any OpenAI-compatible endpoint, and enter a model name.")
                } actions: {
                    SettingsLink { Text("Open Settings…") }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.large)
                }
            } else {
                if model.ai.mode == .full {
                    Label("Full access: commands run without approval", systemImage: "exclamationmark.octagon.fill")
                        .font(.callout.weight(.semibold))
                        .foregroundStyle(.white)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 6)
                        .background(.red)
                }
                transcript
                statusStrip
                if let approval = model.ai.pendingApproval {
                    ApprovalCard(approval: approval, target: targetLabel, focus: $focus).id(approval.id)
                }
                composer
            }
        }
        // The setter does nothing: the two buttons answer, so dismissing can't race the confirmation.
        .alert("\(model.ai.pendingFullConfirm ?? "Full access")?",
               isPresented: Binding(get: { model.ai.pendingFullConfirm != nil }, set: { _ in })) {
            Button("Enable Full Access", role: .destructive) { model.aiConfirmFull() }
            Button("Cancel", role: .cancel) { model.aiCancelFull() }
                .keyboardShortcut(.defaultAction)
        } message: {
            Text("Every command the AI writes runs in this terminal without asking you first. A new chat or another terminal asks again.")
        }
        // A hidden tab's field would keep the keyboard: a Return typed on another tab would send the draft.
        .onChange(of: model.selection) { focus = model.selection == .ai ? .input : nil }
    }

    // MARK: Header

    private var header: some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 1) {
                Text("AI").font(.title3.weight(.semibold))
                Text(model.vault.ai.map { "\($0.model.isEmpty ? "No model" : $0.model) · \($0.preset.title)" } ?? "Not configured")
                    .font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
            }
            Spacer(minLength: 12)
            if model.loadError == nil {
                targetPicker
                Picker("Mode", selection: Binding(get: { model.ai.mode }, set: { model.aiSelectMode($0) })) {
                    ForEach(AIMode.allCases, id: \.self) { Text($0.title).tag($0) }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .fixedSize()
                // Full access needs a target to confirm; picked without one, the control would show it while still Ask.
                .disabled(model.aiTarget == nil)
                // Rebuilt when the confirmation opens or closes: a Full that wasn't confirmed must not stay highlighted.
                .id(model.ai.pendingFullConfirm == nil)
                .help("Ask: every command waits for you. Safe: read-only commands run on their own. Full access: nothing asks.")
                Button { model.aiNewChat() } label: { Label("New Chat", systemImage: "square.and.pencil") }
                    .fixedSize()
            }
        }
        .padding(.horizontal, 16)
        .frame(height: 54)
    }

    @ViewBuilder private var targetPicker: some View {
        let targets = model.aiTargets
        if targets.isEmpty {
            Button("Open Local Terminal", action: openLocal).fixedSize()
        } else {
            Picker("Terminal", selection: Binding(get: { model.ai.targetID }, set: { model.aiSelectTarget($0) })) {
                Text("Pick a terminal").tag(UUID?.none)
                ForEach(targets) { Text(model.aiLabel($0)).tag(Optional($0.id)) }
            }
            .labelsHidden()
            .fixedSize()
            .disabled(model.aiTargetLocked)
            .help(model.aiTargetLocked ? "This chat works in this terminal. Start a new chat to pick another."
                : "The terminal the AI types its commands into")
        }
    }

    /// Opens a shell, makes it the target and stays here.
    private func openLocal() {
        model.openLocalTerminal()
        if let id = model.tabs.last?.focus { model.aiSelectTarget(id) }
        model.selection = .ai
    }

    // MARK: Transcript

    private var transcript: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 12) {
                    ForEach(model.ai.items) { ChatRow(item: $0).id($0.id) }
                }
                .padding(16)
            }
            .overlay { if model.ai.items.isEmpty { emptyState } }
            // Model-written Markdown links: only web pages open.
            .environment(\.openURL, OpenURLAction { ["http", "https"].contains($0.scheme?.lowercased() ?? "") ? .systemAction : .discarded })
            // A new entry, or the last one growing (streamed text).
            .onChange(of: model.ai.items.last?.id) { scrollToBottom(proxy) }
            .onChange(of: model.ai.items.last?.kind) { scrollToBottom(proxy) }
        }
    }

    private func scrollToBottom(_ proxy: ScrollViewProxy) {
        if let id = model.ai.items.last?.id { proxy.scrollTo(id, anchor: .bottom) }
    }

    @ViewBuilder private var emptyState: some View {
        if model.aiTarget == nil {
            ContentUnavailableView {
                Label("Pick a terminal", systemImage: "terminal")
            } description: {
                Text("The AI types its commands into the terminal you pick, where you can watch them run.")
            } actions: {
                if model.aiTargets.isEmpty { Button("Open Local Terminal", action: openLocal) }
            }
        } else {
            ContentUnavailableView {
                Label("Ask for something", systemImage: "sparkles")
            } description: {
                Text("Commands run in \(targetLabel).")
            }
        }
    }

    // MARK: Terminal status

    @ViewBuilder private var statusStrip: some View {
        if let command = model.aiRunningCommand {
            Divider()
            HStack(spacing: 8) {
                if model.ai.busy {
                    ProgressView().controlSize(.small)
                    Text("Running in \(targetLabel): \(Text(command).font(.system(.callout, design: .monospaced)))")
                        .lineLimit(1).truncationMode(.middle)
                    Spacer(minLength: 0)
                } else {
                    Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                    Text(model.aiTerminalInterrupted
                        ? "Interrupted, but the terminal hasn't shown its prompt yet. Release it once it has."
                        : "A previous command may still be running in the terminal: \(Text(command).font(.system(.callout, design: .monospaced)))")
                        .lineLimit(2).truncationMode(.middle)
                    Spacer(minLength: 8)
                    if !model.aiTerminalInterrupted {
                        Button("Stop") { model.aiStop() }.help("Send Ctrl-C to that command")
                    }
                    Button("Release") { model.aiReleaseTerminal() }.help("The terminal is free again: let the AI type there")
                }
            }
            .font(.callout)
            .controlSize(.small)
            .padding(.horizontal, 16)
            .padding(.vertical, 6)
            .background(Color.primary.opacity(0.04))
        }
    }

    // MARK: Composer

    private var canSend: Bool {
        !model.ai.busy && model.aiTarget != nil && !draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private var composer: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .bottom, spacing: 8) {
                TextField("Ask the AI to do something in the terminal", text: $draft, axis: .vertical)
                    .textFieldStyle(.plain)
                    .lineLimit(1...8)
                    .focused($focus, equals: .input)
                    .onKeyPress(.return, phases: .down) { press in
                        // Return confirming an input method's marked text isn't a send.
                        if (NSApp.keyWindow?.firstResponder as? NSTextView)?.hasMarkedText() == true { return .ignored }
                        if press.modifiers.contains(.shift) || press.modifiers.contains(.option) {
                            NSApp.sendAction(#selector(NSResponder.insertNewlineIgnoringFieldEditor(_:)), to: nil, from: nil)
                        } else {
                            send()
                        }
                        return .handled
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 7)
                    .background(Color(nsColor: .textBackgroundColor), in: RoundedRectangle(cornerRadius: 8))
                    .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(.separator))
                if model.ai.busy {
                    Button("Stop") { model.aiStop() }
                        .help("Stop the AI; a command it is running gets Ctrl-C")
                } else {
                    Button("Send", action: send)
                        .buttonStyle(.borderedProminent)
                        .disabled(!canSend)
                        .help("Return sends, Shift-Return starts a new line")
                }
            }
            .controlSize(.large)
            if model.ai.mode == .safe {
                Text("Read-only commands run automatically. Output is sent to the model provider.")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        .padding(12)
    }

    private func send() {
        guard canSend else { return }
        model.aiSend(draft)
        draft = ""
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
                .padding(.leading, 80)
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
    let outcome: CommandOutcome?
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
            if let outcome {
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
        }
        .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 8))
        .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(.separator))
    }

    @ViewBuilder private var status: some View {
        if let outcome {
            if outcome.timedOut {
                Text("still running").foregroundStyle(.orange)
            } else if let code = outcome.exitCode {
                Text("exit \(code)").foregroundStyle(code == 0 ? Color.secondary : .red)
            }
        } else {
            ProgressView().controlSize(.small)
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
    let approval: AIChat.PendingApproval
    let target: String
    var focus: FocusState<AIView.Focus?>.Binding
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
                    .focused(focus, equals: .edit)
                    .onKeyPress(.return) { .handled }  // neither runs nor adds a newline (the policy rejects those)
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
                    focus.wrappedValue = editing ? .edit : .input
                }
                Button("Run") { approval.reply(.run(command)) }
                    .buttonStyle(.borderedProminent)
                    .disabled(command.isEmpty)
            }
        }
        .padding(12)
        .background(Color.orange.opacity(0.08), in: RoundedRectangle(cornerRadius: 10))
        .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(Color.orange.opacity(0.5)))
        .padding(.horizontal, 16)
        .padding(.bottom, 4)
    }
}
