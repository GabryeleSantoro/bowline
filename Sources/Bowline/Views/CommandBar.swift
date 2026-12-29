import BowlineCore
import SwiftUI

/// Optional helper under the terminal. Never touches terminal keystrokes; Enter types the line into the focused pane.
private struct PathResult { var text: String; var list: [Suggestion] }

struct CommandBar: View {
    @Environment(AppModel.self) private var model
    @State private var text = ""
    @State private var selected = 0
    @State private var altScreen = false
    @State private var sudoChip = false
    @State private var probe = PathProbe()
    /// Path completions and the exact text they were made for; shown only while the bar still holds that text.
    @State private var paths = PathResult(text: "", list: [])
    @FocusState private var focused: Bool
    /// Text-to-command: the bar holds a description instead of a command until Enter.
    @State private var prompting = false
    @State private var generating: Task<Void, Never>?
    @State private var promptError: String?
    @State private var selection: TextSelection?

    private static let height: CGFloat = 36

    private var ai: Bool { model.barMode == .ai }

    private var suggestions: [Suggestion] {
        // Leading only: a trailing space is what asks for `<cmd> ` options. Whitespace-only input stays empty.
        let input = String(text.drop(while: \.isWhitespace))
        guard !ai, model.gate.isActive(), let pane = model.focusedPane, !input.isEmpty, !prompting else { return [] }
        let base = SuggestionEngine.suggest(for: input, history: model.history.entries(scope: model.scope(for: pane)), snippets: model.vault.snippets)
        return base + (paths.text == text ? paths.list : [])
    }

    var body: some View {
        let list = suggestions
        VStack(spacing: 0) {
            if ai || !altScreen {
                Divider()
                HStack(spacing: 8) {
                    Picker("Input", selection: Bindable(model).barMode) {
                        Text("Command").tag(BarMode.command)
                        Text("AI").tag(BarMode.ai)
                    }
                    .labelsHidden()
                    .fixedSize()
                    .help("Command types into the terminal. AI (⇧⌘I) asks the AI to work in it.")
                    if ai {
                        if let pane = model.focusedPane { AIBar(session: pane) }
                    } else {
                        commandField(list)
                    }
                }
                .padding(.horizontal, 8)
                .frame(height: Self.height)  // the same in both modes: switching must not resize the terminal
            }
        }
        .background(.bar)
        // Floats above the field, so the bar keeps one height and the terminal never resizes (SIGWINCH) while typing.
        // Bottom-aligned and padded by the bar's height: an alignment guide here is ignored and covers the field.
        .overlay(alignment: .bottom) {
            if !ai, !altScreen, !list.isEmpty || sudoChip || promptError != nil {
                popup(list).padding(.bottom, Self.height)
            }
        }
        .onChange(of: text) { selected = 0 }
        // Debounced: a new keystroke cancels this task before it probes.
        .task(id: text) {
            let line = text
            guard !prompting, model.gate.isActive(), let pane = model.focusedPane, PathComplete.lastToken(of: line) != nil else { return }
            try? await Task.sleep(for: .milliseconds(150))
            guard !Task.isCancelled else { return }
            let list = await probe.suggestions(for: line, in: pane)
            if !Task.isCancelled { paths = PathResult(text: line, list: list) }
        }
        .onAppear { focused = !ai; takeDraft() }
        .onChange(of: model.barMode) {
            guard !ai else { return }
            if altScreen { model.focusTerminal() } else { focused = true }  // no Command field over vim or less
        }
        .onDisappear { model.sudoArm.disarm() }
        // At most once a second, and only does work while a bar-sent sudo is armed.
        .task {
            while !Task.isCancelled {
                let show = model.sudoPromptShowing()
                if show != sudoChip { sudoChip = show }
                try? await Task.sleep(for: .seconds(1))
            }
        }
        .onChange(of: model.barDraft) { takeDraft() }
        // Polled: the alt-screen flag isn't observable.
        .task {
            while !Task.isCancelled {
                let alt = model.focusedPane?.view.terminalContentSnapshot(region: .history(maximumScrollbackRows: 0))?.inputState.isAlternateBuffer ?? false
                if alt != altScreen {
                    // The field is going away: its focus goes to the pane, or vim/less would not get the keys.
                    if alt, focused, !ai { model.focusTerminal() }
                    altScreen = alt
                }
                try? await Task.sleep(for: .milliseconds(300))
            }
        }
    }

    private func commandField(_ list: [Suggestion]) -> some View {
        TextField(prompting ? "Describe what you want…" : "Command", text: $text, selection: $selection)
            .textFieldStyle(.plain)
            .font(.system(.body, design: .monospaced))
            .focused($focused)
            .onSubmit {
                if prompting { return generate() }
                guard let line = HistoryStore.sendable(text) else { return }
                model.sendFromBar(line)
                text = ""
            }
            .onKeyPress(.upArrow) { selected = max(selected - 1, 0); return .handled }
            .onKeyPress(.downArrow) {
                if text.isEmpty, !prompting, model.commandPromptClient != nil { prompting = true; promptError = nil; return .handled }
                selected = min(selected + 1, max(list.count - 1, 0)); return .handled }
            .onKeyPress(.tab) {
                guard list.indices.contains(selected) else { return .handled }
                fill(list[selected].accepted(on: text))
                return .handled
            }
            .onKeyPress(.escape) {
                if prompting { cancelPrompt(); return .handled }
                model.sudoArm.disarm()
                model.showCommandBar = false // gives the pane focus back
                return .handled
            }
    }

    /// Suggestion rows, sudo chip and AI error, drawn over the terminal just above the field.
    private func popup(_ list: [Suggestion]) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            Divider()
            ForEach(Array(list.enumerated()), id: \.offset) { i, s in
                HStack {
                    Text(s.text).font(.system(.body, design: .monospaced)).lineLimit(1)
                    if let d = s.detail { Text(d).foregroundStyle(.secondary) }
                    Spacer()
                }
                .padding(.horizontal, 10).padding(.vertical, 3)
                .background(i == selected ? Color.accentColor.opacity(0.25) : .clear)
                .contentShape(Rectangle())
                .onTapGesture { fill(s.accepted(on: text)); focused = true }
            }
            if sudoChip {
                Button("Fill password") { model.fillSudoPassword(); sudoChip = false }
                    .keyboardShortcut(.return, modifiers: .command)
                    .padding(.horizontal, 10).padding(.top, 4)
            }
            if let promptError {
                Text(promptError).font(.caption).foregroundStyle(.red).lineLimit(2).padding(.horizontal, 10).padding(.top, 4)
            }
        }
        .padding(.bottom, 4)
        .fixedSize(horizontal: false, vertical: true)
        .background(.bar)
    }

    private func generate() {
        let request = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard generating == nil, !request.isEmpty, let client = model.commandPromptClient else { return }
        promptError = nil
        generating = Task {
            do {
                let command = try await model.generateCommand(request, client: client)
                guard !Task.isCancelled else { return }
                // Back to normal mode with the command selected; it only runs on a second Enter.
                prompting = false
                text = command
                selection = TextSelection(range: command.startIndex..<command.endIndex)
            } catch is CancellationError {
            } catch {
                if !Task.isCancelled { promptError = Self.message(error) }
            }
            generating = nil
        }
    }

    private func cancelPrompt() {
        generating?.cancel()
        generating = nil
        prompting = false
        promptError = nil
        text = ""
    }

    static func message(_ error: Error) -> String {
        switch error as? ChatError {
        case .http(let c)?: return c == 401 || c == 403 ? "AI key rejected (\(c))" : "AI request failed (\(c))"
        case .api(let m)?: return m
        case .truncatedStream?: return "AI reply was cut off"
        case nil: return "AI request failed"
        }
    }

    /// Replaces the line with the caret at its end; left alone, the caret would stay mid-word.
    private func fill(_ line: String) {
        text = line
        selection = TextSelection(insertionPoint: line.endIndex)
    }

    private func takeDraft() {
        guard let d = model.barDraft else { return }
        fill(d)
        model.barDraft = nil
        focused = true
    }
}
