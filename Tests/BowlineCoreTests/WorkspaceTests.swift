import Foundation
import Testing
@testable import BowlineCore

@Suite struct WorkspaceTests {
    let a = UUID(), b = UUID(), c = UUID()

    func sample() -> Workspace {
        let ids = [UUID(), UUID(), UUID()]
        return Workspace(name: "prod",
                         layout: .split(.horizontal, [.pane(ids[0]), .split(.vertical, [.pane(ids[1]), .pane(ids[2])])]),
                         panes: [WorkspacePane(hostID: a, title: "web"), WorkspacePane(hostID: b), WorkspacePane(hostID: nil, cwd: "/tmp")])
    }

    @Test func layoutRoundTrips() throws {
        let w = sample()
        let back = try JSONDecoder().decode(Workspace.self, from: JSONEncoder().encode(w))
        #expect(back == w)
    }

    @Test func oldVaultDecodesWithoutWorkspaces() throws {
        let json = #"{"version":1,"hosts":[],"groups":[]}"#
        let v = try JSONDecoder().decode(VaultData.self, from: Data(json.utf8))
        #expect(v.workspaces.isEmpty && v.lastSession == nil)
    }

    @Test func vaultRoundTripsWorkspaces() throws {
        let v = VaultData(workspaces: [sample()], lastSession: [sample()])
        #expect(try JSONDecoder().decode(VaultData.self, from: JSONEncoder().encode(v)) == v)
    }

    @Test func prunedDropsDeletedHosts() {
        let w = sample().pruned(hostIDs: [a])
        #expect(w?.panes.count == 2) // host a + the local pane; b is gone
        #expect(w?.layout.panes.count == 2)
        #expect(w?.panes.map(\.hostID) == [a, nil])
    }

    @Test func prunedAllGoneIsNil() {
        let w = Workspace(name: "x", layout: .pane(UUID()), panes: [WorkspacePane(hostID: b)])
        #expect(w.pruned(hostIDs: []) == nil)
    }

    @Test func instantiateGivesFreshIDsInOrder() {
        let w = sample()
        let (layout, ids) = w.instantiate()
        #expect(ids.count == 3 && layout.panes == ids)
        #expect(Set(ids).isDisjoint(with: w.layout.panes))
    }
}
