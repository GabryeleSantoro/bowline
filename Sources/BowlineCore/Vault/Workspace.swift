import Foundation

/// One pane of a saved workspace. `hostID == nil` is a local shell.
public struct WorkspacePane: Codable, Hashable, Sendable {
    public var hostID: UUID?
    public var title: String?
    /// Working directory to start in (local panes only; remote cwd restore is not attempted).
    public var cwd: String?

    public init(hostID: UUID?, title: String? = nil, cwd: String? = nil) {
        self.hostID = hostID
        self.title = title
        self.cwd = cwd
    }
}

/// A tab's split layout with the hosts to open in it. Layout leaves are placeholder ids; `panes` follows reading order.
public struct Workspace: Codable, Equatable, Identifiable, Sendable {
    public var id: UUID
    public var name: String
    public var layout: PaneLayout
    public var panes: [WorkspacePane]
    /// Index into `panes` of the focused pane.
    public var focus: Int

    public init(id: UUID = UUID(), name: String, layout: PaneLayout, panes: [WorkspacePane], focus: Int = 0) {
        self.id = id
        self.name = name
        self.layout = layout
        self.panes = panes
        self.focus = focus
    }

    /// Without panes whose host was deleted; `nil` when nothing is left. Local panes stay.
    public func pruned(hostIDs: Set<UUID>) -> Workspace? {
        let ids = layout.panes
        guard ids.count == panes.count else { return nil }
        var rest = layout
        var kept: [WorkspacePane] = []
        for (id, pane) in zip(ids, panes) {
            if let h = pane.hostID, !hostIDs.contains(h) {
                guard let l = rest.removing(id) else { return nil }
                rest = l
            } else {
                kept.append(pane)
            }
        }
        var w = self
        w.layout = rest
        w.panes = kept
        w.focus = min(max(focus, 0), kept.count - 1)
        return w
    }

    /// The layout with fresh leaf ids (reading order), ready to attach to new sessions.
    public func instantiate() -> (layout: PaneLayout, ids: [UUID]) {
        let l = layout.mapPanes { _ in UUID() }
        return (l, l.panes)
    }
}
