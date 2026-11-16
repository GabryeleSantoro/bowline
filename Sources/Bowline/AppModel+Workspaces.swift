import AppKit
import BowlineCore

extension AppModel {
    /// The tab's layout and hosts as a template. Serial panes can't be reopened from a host id, so they're left out.
    func workspace(of tab: TerminalTab, name: String) -> Workspace? {
        var layout = tab.layout
        var panes: [WorkspacePane] = []
        var focus = 0
        for id in tab.layout.panes {
            guard let s = session(id) else { continue }
            if case .serial = s.kind {
                guard let rest = layout.removing(id) else { return nil }
                layout = rest
                continue
            }
            if id == tab.focus { focus = panes.count }
            panes.append(WorkspacePane(hostID: s.hostID, title: s.title, cwd: s.cwd))
        }
        guard !panes.isEmpty else { return nil }
        return Workspace(name: name, layout: layout, panes: panes, focus: focus)
    }

    /// Reopens a template as a tab; hosts deleted since are skipped. Also the entry point for multi-host snippet runs.
    func openWorkspace(_ workspace: Workspace) {
        guard let w = workspace.pruned(hostIDs: Set(vault.hosts.map(\.id))) else { return NSSound.beep() }
        let new: [TerminalSession] = w.panes.map { pane in
            pane.hostID.flatMap { h in vault.hosts.first { $0.id == h } }.map { makeSession($0) }
                ?? localSession(directory: pane.cwd)
        }
        let ids = Dictionary(uniqueKeysWithValues: zip(w.layout.panes, new.map(\.id)))
        let layout = w.layout.mapPanes { ids[$0]! }
        openTab(new, layout: layout, focus: w.focus, name: w.name.isEmpty ? nil : w.name)
    }

    func saveCurrentWorkspace() {
        guard let t = currentTabIndex else { return }
        let alert = NSAlert()
        alert.messageText = "Save workspace"
        alert.informativeText = "Reopen this layout and its hosts later from the command palette."
        let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 260, height: 24))
        field.stringValue = title(of: tabs[t])
        alert.accessoryView = field
        alert.addButton(withTitle: "Save")
        alert.addButton(withTitle: "Cancel")
        alert.window.initialFirstResponder = field
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        let name = field.stringValue.trimmingCharacters(in: .whitespaces)
        guard !name.isEmpty, var w = workspace(of: tabs[t], name: name) else { return NSSound.beep() }
        // Same name replaces, so saving again updates a template.
        if let i = vault.workspaces.firstIndex(where: { $0.name == name }) {
            w.id = vault.workspaces[i].id
            vault.workspaces[i] = w
        } else {
            vault.workspaces.append(w)
        }
    }

    func deleteWorkspace(_ id: UUID) { vault.workspaces.removeAll { $0.id == id } }
}

extension AppModel {
    /// Reopens the tabs left open at last quit (Settings → General can turn it off).
    func restoreLastSession() {
        guard loadError == nil, UserDefaults.standard.object(forKey: "restoreTabs") as? Bool ?? true else { return }
        let last = vault.lastSession ?? []
        let first = selection
        last.forEach(openWorkspace)
        if !last.isEmpty { selection = tabs.first.map { .tab($0.id) } ?? first }
    }
}
