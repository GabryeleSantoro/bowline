import BowlineCore
import SwiftUI

/// Optional helper under the terminal. Never touches terminal keystrokes; Enter types the line into the focused pane.
private struct PathResult { var text: String; var list: [Suggestion] }

struct CommandBar: View {
    @Environment(AppModel.self) private var model
    @State private var text = ""
    @State private var selected = 0
    @State private var altScreen = false
    @State private var probe = PathProbe()
    /// Path completions and the exact text they were made for; shown only while the bar still holds that text.
    @State private var paths = PathResult(text: "", list: [])
    @FocusState private var focused: Bool

    private var suggestions: [Suggestion] {
        let input = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard model.gate.isActive(), let pane = model.focusedPane, !input.isEmpty else { return [] }
        let base = SuggestionEngine.suggest(for: input, history: model.history.entries(scope: model.scope(for: pane)), snippets: model.vault.snippets)
        return base + (paths.text == text ? paths.list : [])
    }

    var body: some View {
        let list = suggestions
        VStack(spacing: 0) {
            if !altScreen {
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
                    .onTapGesture { text = s.text; focused = true }
                }
                TextField("Command", text: $text)
                    .textFieldStyle(.plain)
                    .font(.system(.body, design: .monospaced))
                    .padding(8)
                    .focused($focused)
                    .onSubmit {
                        guard let line = HistoryStore.sendable(text) else { return }
                        model.sendFromBar(line)
                        text = ""
                    }
                    .onKeyPress(.upArrow) { selected = max(selected - 1, 0); return .handled }
                    .onKeyPress(.downArrow) { selected = min(selected + 1, max(list.count - 1, 0)); return .handled }
                    .onKeyPress(.tab) {
                        guard list.indices.contains(selected) else { return .handled }
                        text = list[selected].text
                        return .handled
                    }
                    .onKeyPress(.escape) {
                        model.showCommandBar = false
                        if let p = model.focusedPane { p.view.window?.makeFirstResponder(p.view) }
                        return .handled
                    }
            }
        }
        .background(.bar)
        .onChange(of: text) { selected = 0 }
        // Debounced: a new keystroke cancels this task before it probes.
        .task(id: text) {
            let line = text
            guard model.gate.isActive(), let pane = model.focusedPane, PathComplete.lastToken(of: line) != nil else { return }
            try? await Task.sleep(for: .milliseconds(150))
            guard !Task.isCancelled else { return }
            let list = await probe.suggestions(for: line, in: pane)
            if !Task.isCancelled { paths = PathResult(text: line, list: list) }
        }
        .onAppear { focused = true; takeDraft() }
        .onChange(of: model.barDraft) { takeDraft() }
        // Polled: the alt-screen flag isn't observable.
        .task {
            while !Task.isCancelled {
                let alt = model.focusedPane?.view.terminalContentSnapshot(region: .history(maximumScrollbackRows: 0))?.inputState.isAlternateBuffer ?? false
                if alt != altScreen { altScreen = alt }
                try? await Task.sleep(for: .milliseconds(300))
            }
        }
    }

    private func takeDraft() {
        guard let d = model.barDraft else { return }
        text = d
        model.barDraft = nil
        focused = true
    }
}
