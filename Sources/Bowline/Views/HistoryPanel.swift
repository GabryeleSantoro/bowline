import BowlineCore
import SwiftUI

/// The ⌘. side panel: Snippets or History for the focused pane.
struct InspectorPanel: View {
    @State private var tab = Tab.snippets
    enum Tab { case snippets, history }

    var body: some View {
        VStack(spacing: 0) {
            Picker("", selection: $tab) {
                Text("Snippets").tag(Tab.snippets)
                Text("History").tag(Tab.history)
            }
            .pickerStyle(.segmented).labelsHidden().padding(8)
            switch tab {
            case .snippets: SnippetsPanel()
            case .history: HistoryPanel()
            }
        }
        .inspectorColumnWidth(min: 220, ideal: 280, max: 420)
    }
}

struct HistoryPanel: View {
    @Environment(AppModel.self) private var model
    @State private var query = ""

    private var shown: [HistoryEntry] {
        guard let pane = model.focusedPane else { return [] }
        let q = query.trimmingCharacters(in: .whitespaces)
        // Imported entries carry an old date, so sort by it rather than trust insertion order.
        return model.history.entries(scope: model.scope(for: pane))
            .sorted { $0.lastUsed > $1.lastUsed }
            .filter { q.isEmpty || $0.command.localizedCaseInsensitiveContains(q) }
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                TextField("Search history", text: $query).textFieldStyle(.roundedBorder)
                Button { model.pickAndImportHistory() } label: { Image(systemName: "square.and.arrow.down") }
                    .help("Import ~/.zsh_history or ~/.bash_history")
                    .disabled(model.focusedPane == nil)
            }
            .padding(.horizontal, 8).padding(.bottom, 8)
            List(shown, id: \.command) { e in
                Text(e.command).font(.system(.body, design: .monospaced)).lineLimit(2)
                    .contextMenu {
                        Button("Run") { model.sendFromBar(e.command) }
                        Button("Paste into bar") { model.barMode = .command; model.showCommandBar = true; model.barDraft = e.command }
                        Button("Save as snippet") { model.saveAsSnippet(e.command) }
                        Divider()
                        Button("Delete") {
                            if let pane = model.focusedPane { model.history.remove(e.command, scope: model.scope(for: pane)); model.saveHistory() }
                        }
                    }
            }
            .overlay {
                if model.focusedPane == nil { ContentUnavailableView("No terminal", systemImage: "terminal") }
                else if shown.isEmpty { ContentUnavailableView("No history", systemImage: "clock") }
            }
        }
    }
}
