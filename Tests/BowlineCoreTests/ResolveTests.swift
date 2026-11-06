import Foundation
import Testing
@testable import BowlineCore

@Test func hostOverridesGroupPerField() {
    let g = HostGroup(label: "prod", settings: .init(port: 2222, username: "ubuntu"))
    let h = Host(label: "web", address: "10.0.0.1", groupID: g.id, settings: .init(username: "root"))
    let r = VaultData(hosts: [h], groups: [g]).resolve(h)
    #expect(r == ResolvedConnection(address: "10.0.0.1", port: 2222, username: "root", password: nil))
}

@Test func nestedGroupsInheritNearestFirst() {
    let parent = HostGroup(label: "p", settings: .init(port: 2200, username: "parent", password: "pp"))
    let child = HostGroup(label: "c", parentID: parent.id, settings: .init(username: "a"))
    let h = Host(label: "h", address: "x", groupID: child.id)
    let r = VaultData(hosts: [h], groups: [parent, child]).resolve(h)
    #expect(r == ResolvedConnection(address: "x", port: 2200, username: "a", password: "pp"))
}

@Test func defaultsWhenNothingSet() {
    let h = Host(label: "h", address: "x")
    #expect(VaultData(hosts: [h]).resolve(h) == ResolvedConnection(address: "x", port: 22, username: nil, password: nil))
}

@Test func cycleDoesNotHang() {
    var a = HostGroup(label: "a")
    var b = HostGroup(label: "b")
    a.parentID = b.id
    b.parentID = a.id
    let v = VaultData(groups: [a, b])
    #expect(v.ancestors(of: a.id).map(\.id) == [a.id, b.id])
    #expect(v.descendantIDs(of: a.id) == [a.id, b.id])
    let h = Host(label: "h", address: "x", groupID: a.id)
    #expect(v.resolve(h).port == 22)
}

@Test func filterByGroupIncludesSubgroups() {
    let parent = HostGroup(label: "p")
    let child = HostGroup(label: "c", parentID: parent.id)
    let inChild = Host(label: "in-child", address: "1", groupID: child.id)
    let loose = Host(label: "loose", address: "2")
    let v = VaultData(hosts: [inChild, loose], groups: [parent, child])
    #expect(v.hosts(inGroup: parent.id, query: "", tags: []).map(\.label) == ["in-child"])
    #expect(v.hosts(inGroup: nil, query: "", tags: []).map(\.label) == ["in-child", "loose"])
}

@Test func filterQueryMatchesLabelAddressUserTagsCaseInsensitive() {
    let h = Host(label: "Web", address: "db.Example.com", tags: ["EU"], settings: .init(username: "Deploy"))
    let v = VaultData(hosts: [h])
    for q in ["web", "EXAMPLE", "deploy", "eu", "  web "] {
        #expect(v.hosts(inGroup: nil, query: q, tags: []).count == 1, "\(q)")
    }
    #expect(v.hosts(inGroup: nil, query: "nomatch", tags: []).isEmpty)
}

@Test func tagFilterRequiresAllTags() {
    let h = Host(label: "h", address: "x", tags: ["db", "prod"])
    let v = VaultData(hosts: [h])
    #expect(v.hosts(inGroup: nil, query: "", tags: ["db"]).count == 1)
    #expect(v.hosts(inGroup: nil, query: "", tags: ["db", "prod"]).count == 1)
    #expect(v.hosts(inGroup: nil, query: "", tags: ["db", "eu"]).isEmpty)
    #expect(VaultData(hosts: [h, Host(label: "i", address: "y", tags: ["eu", "db"])]).allTags == ["db", "eu", "prod"])
}

@Test func oldVaultJSONWithoutNewFieldsDecodes() throws {
    let json = #"{"version":1,"hosts":[{"id":"6F9619FF-8B86-D011-B42D-00C04FC964FF","label":"h","address":"x","tags":[],"settings":{}}],"groups":[]}"#
    let v = try JSONDecoder().decode(VaultData.self, from: Data(json.utf8))
    #expect(v.hosts.first?.settings == ConnectionSettings())
}

@Test func groupTreeNestsAndSurfacesCycles() {
    let root = HostGroup(label: "root")
    let child = HostGroup(label: "child", parentID: root.id)
    var a = HostGroup(label: "a")
    var b = HostGroup(label: "b")
    a.parentID = b.id
    b.parentID = a.id
    let tree = VaultData(groups: [root, child, a, b]).groupTree()
    #expect(tree.first?.group.label == "root")
    #expect(tree.first?.children?.map(\.group.label) == ["child"])
    let all = tree.flatMap { [$0] + ($0.children ?? []) + ($0.children ?? []).flatMap { $0.children ?? [] } }.map(\.group.label)
    #expect(Set(all) == ["root", "child", "a", "b"])  // cyclic groups still shown, each once
    #expect(all.count == 4)
}
