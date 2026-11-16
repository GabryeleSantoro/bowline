import Foundation

/// The panes of one tab: a tree of splits whose leaves are session IDs.
public indirect enum PaneLayout: Equatable, Sendable, Codable {
    /// `.horizontal` puts children side by side, `.vertical` stacks them.
    public enum Axis: String, Sendable, Codable { case horizontal, vertical }

    case pane(UUID)
    case split(Axis, [PaneLayout])

    public static let maxPanes = 16

    /// Leaves in reading order.
    public var panes: [UUID] {
        switch self {
        case let .pane(id): [id]
        case let .split(_, children): children.flatMap(\.panes)
        }
    }

    /// Puts `new` right of / below `target`. Splitting along the parent's axis adds a sibling,
    /// so ⌘D ⌘D ⌘D gives four equal columns rather than nested halves.
    public func splitting(_ target: UUID, with new: UUID, axis: Axis) -> PaneLayout {
        switch self {
        case .pane(target):
            return .split(axis, [self, .pane(new)])
        case .pane:
            return self
        case let .split(a, children):
            if a == axis, let i = children.firstIndex(of: .pane(target)) {
                var c = children
                c.insert(.pane(new), at: i + 1)
                return .split(a, c)
            }
            return .split(a, children.map { $0.splitting(target, with: new, axis: axis) })
        }
    }

    /// The layout without `target`. A split left with one child becomes that child; `nil` when nothing is left.
    public func removing(_ target: UUID) -> PaneLayout? {
        switch self {
        case let .pane(id):
            return id == target ? nil : self
        case let .split(a, children):
            let rest = children.compactMap { $0.removing(target) }
            return rest.count > 1 ? .split(a, rest) : rest.first
        }
    }

    /// A near-square grid in reading order: 4 → 2×2, 5 → 3 + 2.
    public static func grid(_ ids: [UUID]) -> PaneLayout? {
        guard !ids.isEmpty else { return nil }
        let cols = Int(Double(ids.count).squareRoot().rounded(.up))
        let rows: [PaneLayout] = stride(from: 0, to: ids.count, by: cols).map { i in
            let row = ids[i..<min(i + cols, ids.count)].map(PaneLayout.pane)
            return row.count == 1 ? row[0] : .split(.horizontal, row)
        }
        return rows.count == 1 ? rows[0] : .split(.vertical, rows)
    }
}

extension PaneLayout {
    /// The same shape with every leaf passed through `f`.
    public func mapPanes(_ f: (UUID) -> UUID) -> PaneLayout {
        switch self {
        case let .pane(id): .pane(f(id))
        case let .split(a, children): .split(a, children.map { $0.mapPanes(f) })
        }
    }
}
