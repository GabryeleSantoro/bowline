import Foundation
import Testing
@testable import BowlineCore

@Test func invalidAddressIsSkipped() {
    let p = ImportPreview(hosts: ["-oProxyCommand=x", "a\nUser root", ""].map { ImportedHost(label: "x", address: $0) })
    #expect(p.hosts.isEmpty)
    #expect(p.skipped.count == 3)
}

@Test func invalidPortIsSkipped() {
    let p = ImportPreview(hosts: [0, 70000].map { ImportedHost(label: "x", address: "h", port: $0) })
    #expect(p.hosts.isEmpty)
    #expect(p.skipped.count == 2)
}

@Test func badOptionalFieldsAreDroppedWithNote() throws {
    let p = ImportPreview(hosts: [ImportedHost(label: "x", address: " h ", username: "a\nProxyCommand x", proxy: "ftp://x",
                                               forwards: [PortForward(kind: .dynamic, bindPort: 0)])])
    let h = try #require(p.hosts.first)
    #expect(h.address == "h")
    #expect(h.username == nil)
    #expect(h.proxy == nil)
    #expect(h.forwards.isEmpty)
    #expect(h.notes.count == 3)
}

@Test func invalidHopIsDroppedWithNote() throws {
    let bad = ImportedHost(label: "bad", address: "-x")
    let p = ImportPreview(hosts: [ImportedHost(label: "a", address: "a", jumps: [bad.id]), bad])
    let a = try #require(p.hosts.first)
    #expect(a.jumps.isEmpty)
    #expect(a.notes.count == 1)
}

@Test func emptyLabelBecomesAddress() {
    #expect(ImportPreview(hosts: [ImportedHost(label: " ", address: "h")]).hosts.first?.label == "h")
}

@Test func applyCreatesNestedGroupsOnce() throws {
    let prod = HostGroup(label: "Prod")
    for start in [VaultData(), VaultData(groups: [prod])] {
        var v = start
        let p = ImportPreview(hosts: ["a", "b"].map { ImportedHost(label: $0, address: $0, groupPath: ["Prod", "Web"]) })
        #expect(v.apply(p, selected: Set(p.hosts.map(\.id))) == 2)
        #expect(v.groups.count == 2)
        let web = try #require(v.groups.first { $0.label == "Web" })
        #expect(web.parentID == v.groups.first { $0.label == "Prod" }?.id)
        #expect(v.hosts.allSatisfy { $0.groupID == web.id })
        if !start.groups.isEmpty { #expect(web.parentID == prod.id) }
    }
}

@Test func applyTwiceAddsNothingNew() {
    var v = VaultData()
    let p = ImportPreview(hosts: [
        ImportedHost(label: "a", address: "A.example", username: "u", groupPath: ["G"]),
        ImportedHost(label: "t", address: "t", transport: .telnet),
    ])
    v.apply(p, selected: Set(p.hosts.map(\.id)))
    let before = v
    #expect(p.hosts.allSatisfy { v.existingHost(like: $0) != nil })
    #expect(v.apply(p, selected: Set(p.hosts.filter { v.existingHost(like: $0) == nil }.map(\.id))) == 0)
    #expect(v == before)
}

@Test func sameAddressOtherUserIsNotADuplicate() {
    let v = VaultData(hosts: [Host(label: "", address: "h", settings: .init(username: "root"))])
    #expect(v.existingHost(like: ImportedHost(label: "", address: "h", username: "deploy")) == nil)
    #expect(v.existingHost(like: ImportedHost(label: "", address: "H", port: 22, username: "root")) == v.hosts[0].id)
}

@Test func unselectedHopIsImported() throws {
    let b = ImportedHost(label: "b", address: "b")
    let a = ImportedHost(label: "a", address: "a", jumps: [b.id])
    var v = VaultData()
    #expect(v.apply(ImportPreview(hosts: [a, b]), selected: [a.id]) == 2)
    let bID = try #require(v.hosts.first { $0.label == "b" }?.id)
    #expect(v.hosts.first { $0.label == "a" }?.settings.jumpHostIDs == [bID])
}

@Test func unselectedHopReusesVaultHost() {
    let old = Host(label: "old b", address: "b")
    let b = ImportedHost(label: "b", address: "b")
    let a = ImportedHost(label: "a", address: "a", jumps: [b.id])
    var v = VaultData(hosts: [old])
    #expect(v.apply(ImportPreview(hosts: [a, b]), selected: [a.id]) == 1)
    #expect(v.hosts.first { $0.label == "a" }?.settings.jumpHostIDs == [old.id])
}

@Test func circularHopsTerminate() {
    let a = UUID(), b = UUID()
    var v = VaultData()
    let p = ImportPreview(hosts: [ImportedHost(id: a, label: "a", address: "a", jumps: [b]),
                                  ImportedHost(id: b, label: "b", address: "b", jumps: [a])])
    #expect(v.apply(p, selected: [a]) == 2)
}

@Test func forwardsAndKeysAttach() throws {
    let key = UUID()
    let h = ImportedHost(label: "a", address: "a", keyFile: "/k",
                         forwards: [PortForward(kind: .dynamic, bindPort: 1080, autoStart: true)])
    var v = VaultData()
    v.apply(ImportPreview(hosts: [h]), selected: [h.id], keys: ["/k": key])
    #expect(v.hosts[0].settings.keyID == key)
    let rule = try #require(v.forwards.first)
    #expect(rule.hostID == v.hosts[0].id)
    #expect(!rule.autoStart)
}

@Test func additionsIncludePulledInHops() {
    let c = ImportedHost(label: "c", address: "c")
    let b = ImportedHost(label: "b", address: "b", jumps: [c.id])
    let a = ImportedHost(label: "a", address: "a", jumps: [b.id])
    let p = ImportPreview(hosts: [a, b, c])
    #expect(VaultData().additions(p, selected: [a.id]) == [a.id, b.id, c.id])
    #expect(VaultData(hosts: [Host(label: "", address: "b")]).additions(p, selected: [a.id]) == [a.id])
    #expect(VaultData().additions(p, selected: []).isEmpty)
}

@Test func reimportMatchesHostsThatInheritFromTheirGroup() {
    let g = HostGroup(label: "Prod", settings: .init(port: 2222, username: "root"))
    var v = VaultData(groups: [g])
    let p = ImportPreview(hosts: [ImportedHost(label: "a", address: "a", groupPath: ["Prod"]),
                                  ImportedHost(label: "b", address: "b", groupPath: ["Prod", "New"])])
    #expect(v.apply(p, selected: Set(p.hosts.map(\.id))) == 2)
    #expect(p.hosts.allSatisfy { v.existingHost(like: $0) != nil })
    #expect(v.existingHost(like: ImportedHost(label: "a", address: "a", username: "other", groupPath: ["Prod"])) == nil)
}
