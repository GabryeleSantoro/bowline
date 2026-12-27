import AppKit
import BowlineCore

struct SnippetDraft: Identifiable {
    let id = UUID()
    var snippet: Snippet
    var isNew: Bool
}

extension Snippet {
    /// The label, else the first line of the text.
    var displayName: String {
        label.isEmpty ? String(text.split(whereSeparator: \.isNewline).first ?? "") : label
    }
}

extension AppModel {
    func upsert(_ snippet: Snippet) {
        guard snippet.isSavable else { return }
        if let i = vault.snippets.firstIndex(where: { $0.id == snippet.id }) { vault.snippets[i] = snippet } else { vault.snippets.append(snippet) }
    }

    func deleteSnippets(_ ids: Set<UUID>) { vault.snippets.removeAll { ids.contains($0.id) } }

    func upsert(_ package: SnippetPackage) {
        if let i = vault.snippetPackages.firstIndex(where: { $0.id == package.id }) { vault.snippetPackages[i] = package } else { vault.snippetPackages.append(package) }
    }

    func deletePackage(_ id: UUID) { vault.removePackage(id) }

    /// The focused pane of the selected terminal tab; `nil` on Vault, SFTP and Logs.
    var focusedPane: TerminalSession? {
        guard let t = currentTabIndex else { return nil }
        return session(tabs[t].focus)
    }

    /// Types the snippet into the focused pane (Paste, or Run with Return). Typed like the AI agent does: no bracketed paste.
    func send(_ snippet: Snippet, run: Bool) {
        guard let pane = focusedPane else { return NSSound.beep() }
        pane.view.send(txt: snippet.typed(run: run))
    }
}
