import Foundation
import Testing
@testable import BowlineCore

private let plain = "Groups,Label,Tags,Hostname/IP,Protocol,Port,Username,Password\nProd/Web,web1,\"a,b\",10.0.0.1,ssh,2222,root,pw\n,,,h2,,,,\n"

/// Everything but the ids, which differ on every parse.
private func summary(_ p: ImportPreview) -> [ImportedHost] {
    p.hosts.map { var h = $0; h.id = UUID(uuidString: "00000000-0000-0000-0000-000000000000")!; return h }
}

@Test func rowsHandleQuoting() throws {
    #expect(try CSVHosts.rows("a,\"b,1\",\"say \"\"hi\"\"\",\"x\ny\"\n") == [["a", "b,1", "say \"hi\"", "x\ny"]])
}

@Test func csvCRLFEqualsLF() throws {
    #expect(try CSVHosts.rows("a,b\r\nc,\r\n") == CSVHosts.rows("a,b\nc,\n"))
    #expect(try CSVHosts.rows("a,b\nc,") == [["a", "b"], ["c", ""]])
}

@Test func excelVariant() throws {
    let excel = "\u{FEFF}" + plain.replacingOccurrences(of: "\"a,b\"", with: "\"a;b\"").replacingOccurrences(of: ",", with: ";")
        .replacingOccurrences(of: "\"a;b\"", with: "\"a,b\"").replacingOccurrences(of: "\n", with: "\r\n")
    #expect(try summary(CSVHosts.parse(excel)) == summary(CSVHosts.parse(plain)))
}

@Test func parsesTemplateColumns() throws {
    let p = try CSVHosts.parse(plain)
    #expect(summary(p).first == ImportedHost(id: UUID(uuidString: "00000000-0000-0000-0000-000000000000")!, label: "web1",
                                             address: "10.0.0.1", port: 2222, username: "root", password: "pw", transport: .ssh,
                                             groupPath: ["Prod", "Web"], tags: ["a", "b"]))
}

@Test func blankCellsMeanInherit() throws {
    let h = try #require(CSVHosts.parse(plain).hosts.last)
    #expect(h.address == "h2")
    #expect(h.port == nil && h.transport == nil && h.username == nil && h.password == nil && h.groupPath.isEmpty)
}

@Test func otherHeaderNamesAndOrder() throws {
    let h = try #require(CSVHosts.parse("NAME,ip,group\nweb,10.0.0.1,Prod\n").hosts.first)
    #expect(h.label == "web" && h.address == "10.0.0.1" && h.groupPath == ["Prod"])
}

@Test func badRowsAreSkippedWithLineNumber() throws {
    let p = try CSVHosts.parse("Label,Host,Port,Protocol\na,a,abc,\nb,b,,rdp\nc,c,,\n")
    #expect(p.hosts.map(\.label) == ["c"])
    #expect(p.skipped.count == 2)
    #expect(p.skipped.first?.reason == "Row 2: “abc” is not a port")
    #expect(p.skipped.last?.reason == "Row 3: “rdp” is not supported")
}

@Test func missingAddressColumnThrows() {
    #expect(throws: ToolError.self) { try CSVHosts.parse("foo,bar\n1,2\n") }
}

@Test func csvExportHasNoPassword() {
    let identity = Identity(label: "i", username: "u", password: "s3cret")
    let group = HostGroup(label: "g", settings: .init(password: "s3cret"))
    let v = VaultData(hosts: [Host(label: "a", address: "a", groupID: group.id, settings: .init(password: "s3cret")),
                              Host(label: "b", address: "b", settings: .init(identityID: identity.id))],
                      groups: [group], identities: [identity])
    let text = CSVHosts.render(v)
    #expect(!text.contains("s3cret"))
    #expect(text.contains("u"))
}

@Test func csvRoundTrip() throws {
    let outer = HostGroup(label: "a/b", settings: .init(port: 2200))
    let inner = HostGroup(label: "c\\d", parentID: outer.id)
    let v = VaultData(hosts: [
        Host(label: "x, \"y\"", address: "x", groupID: inner.id, tags: ["t1", "t2"], settings: .init(username: "u")),
        Host(label: "m", address: "m", settings: .init(transport: .mosh)),
        Host(label: "t", address: "fe80::1", settings: .init(transport: .telnet)),
    ], groups: [outer, inner])
    var w = VaultData()
    let p = try CSVHosts.parse(CSVHosts.render(v))
    w.apply(p, selected: Set(p.hosts.map(\.id)))
    #expect(w.hosts.map(\.label) == v.hosts.map(\.label))
    #expect(w.hosts.map(\.tags) == v.hosts.map(\.tags))
    #expect(w.hosts.map { w.resolve($0) } == v.hosts.map { v.resolve($0) })
    #expect(w.ancestors(of: w.hosts[0].groupID).map(\.label) == ["c\\d", "a/b"])
}

@Test func loneBackslashInGroupIsLiteral() throws {
    #expect(try CSVHosts.parse("Group,Host\nCORP\\eu/x,h\n").hosts.first?.groupPath == ["CORP\\eu", "x"])
}

@Test func strayQuoteStaysInItsCell() throws {
    let p = try CSVHosts.parse("Label,Host,Password\n5\" rack,a,p\"w1\ndb,b,pw2\n")
    #expect(p.hosts.map(\.label) == ["5\" rack", "db"])
    #expect(p.hosts.map(\.password) == ["p\"w1", "pw2"])
}

@Test func unclosedQuoteThrows() {
    #expect(throws: ToolError.self) { try CSVHosts.parse("Label,Host\n\"a,a\nb,b\n") }
}
