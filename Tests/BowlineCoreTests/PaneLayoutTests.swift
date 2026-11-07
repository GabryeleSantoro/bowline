import Foundation
import Testing
@testable import BowlineCore

private let ids = (0..<6).map { _ in UUID() }

@Test func splittingAlongTheSameAxisAddsSiblings() {
    var l = PaneLayout.pane(ids[0])
    l = l.splitting(ids[0], with: ids[1], axis: .horizontal)
    l = l.splitting(ids[1], with: ids[2], axis: .horizontal)
    l = l.splitting(ids[0], with: ids[3], axis: .horizontal)
    #expect(l == .split(.horizontal, [.pane(ids[0]), .pane(ids[3]), .pane(ids[1]), .pane(ids[2])]))
}

@Test func splittingAcrossAxesNests() {
    let l = PaneLayout.pane(ids[0])
        .splitting(ids[0], with: ids[1], axis: .horizontal)
        .splitting(ids[1], with: ids[2], axis: .vertical)
    #expect(l == .split(.horizontal, [.pane(ids[0]), .split(.vertical, [.pane(ids[1]), .pane(ids[2])])]))
    #expect(l.panes == [ids[0], ids[1], ids[2]])
}

@Test func removingCollapsesSingleChildSplits() {
    let l = PaneLayout.split(.horizontal, [.pane(ids[0]), .split(.vertical, [.pane(ids[1]), .pane(ids[2])])])
    #expect(l.removing(ids[2]) == .split(.horizontal, [.pane(ids[0]), .pane(ids[1])]))
    #expect(l.removing(ids[0]) == .split(.vertical, [.pane(ids[1]), .pane(ids[2])]))
    #expect(PaneLayout.pane(ids[0]).removing(ids[0]) == nil)
    #expect(l.removing(UUID()) == l)
}

@Test func gridIsNearSquare() {
    #expect(PaneLayout.grid([]) == nil)
    #expect(PaneLayout.grid([ids[0]]) == .pane(ids[0]))
    #expect(PaneLayout.grid(Array(ids[0..<4])) == .split(.vertical, [
        .split(.horizontal, [.pane(ids[0]), .pane(ids[1])]),
        .split(.horizontal, [.pane(ids[2]), .pane(ids[3])]),
    ]))
    #expect(PaneLayout.grid(Array(ids[0..<3])) == .split(.vertical, [
        .split(.horizontal, [.pane(ids[0]), .pane(ids[1])]), .pane(ids[2]),
    ]))
    #expect(PaneLayout.grid(Array(ids[0..<5]))?.panes == Array(ids[0..<5]))
}
