import Foundation
import Testing
@testable import BowlineCore

private func export(_ sessions: String) -> String {
    "<?xml version=\"1.0\" encoding=\"UTF-16\"?>\n<VanDyke version=\"3.0\"><key name=\"Sessions\">\(sessions)</key></VanDyke>\n"
}

private let web = """
    <key name="Prod"><key name="web1">
      <string name="Protocol Name">SSH2</string><string name="Hostname">10.0.0.1</string>
      <string name="Username">root</string><dword name="[SSH2] Port">2222</dword><dword name="Port">23</dword>
      <string name="Password V2">02:abcd</string><string name="Identity Filename V2">C:\\k::rawkey</string>
    </key></key>
    """

@Test func parsesNestedSession() throws {
    let h = try #require(SecureCRTImport.parse(export(web)).hosts.first)
    #expect(h.label == "web1" && h.address == "10.0.0.1" && h.port == 2222 && h.username == "root")
    #expect(h.groupPath == ["Prod"] && h.transport == .ssh)
    #expect(h.notes.count == 1)
    #expect(h.notes.first?.contains("C:\\k ") == true)
}

@Test func passwordIsNotKept() throws {
    let h = try #require(SecureCRTImport.parse(export(web)).hosts.first)
    #expect(h.password == nil)
    #expect(!h.notes.joined().contains("abcd"))
}

@Test func telnetUsesPlainPort() throws {
    let h = try SecureCRTImport.parse(export("""
        <key name="sw"><string name="Protocol Name">Telnet</string><string name="Hostname">sw</string>
        <dword name="Port">2323</dword><dword name="[SSH2] Port">22</dword></key>
        """)).hosts.first
    #expect(h?.transport == .telnet && h?.port == 2323)
}

@Test func defaultIsIgnoredAndSerialSkipped() throws {
    let p = try SecureCRTImport.parse(export("""
        <key name="Default"><string name="Hostname"></string></key>
        <key name="com"><string name="Protocol Name">Serial</string><string name="Hostname"></string></key>
        """))
    #expect(p.hosts.isEmpty)
    #expect(p.skipped == [SkippedImport(name: "com", reason: "“Serial” sessions are not supported")])
}

@Test func missingProtocolMeansSSH() throws {
    let h = try SecureCRTImport.parse(export("<key name=\"a\"><string name=\"Hostname\">a</string></key>")).hosts.first
    #expect(h?.transport == .ssh && h?.port == nil)
}

@Test func doctypeIsRefused() {
    let text = "<!DOCTYPE x [<!ENTITY e SYSTEM \"file:///etc/passwd\">]>" + export("<key name=\"a\"><string name=\"Hostname\">&e;</string></key>")
    #expect(throws: ToolError.self) { try SecureCRTImport.parse(text) }
}

@Test func brokenXMLThrows() {
    #expect(throws: ToolError.self) { try SecureCRTImport.parse(String(export(web).dropLast(40))) }
    #expect(throws: ToolError.self) { try SecureCRTImport.parse("<VanDyke version=\"3.0\"></VanDyke>") }
}

@Test func secureCRTFileDetected() throws {
    var utf16 = Data([0xFF, 0xFE])
    utf16.append(try #require(export(web).data(using: .utf16LittleEndian)))
    #expect(try ImportFile.parse(utf16).hosts.map(\.label) == ["web1"])
}

@Test func deepNestingIsRefused() {
    let n = 5000
    let text = export(String(repeating: "<key name=\"/>\">", count: n) + String(repeating: "</key>", count: n))
    #expect(throws: ToolError.self) { try SecureCRTImport.parse(text) }
}

@Test func firewallAndForwardsAreNoted() throws {
    func session(_ extra: String) -> String { export("<key name=\"a\"><string name=\"Hostname\">a</string>\(extra)</key>") }
    let lost = try SecureCRTImport.parse(session("""
        <string name="Firewall Name">Session:bastion</string>
        <array name="Port Forward Table V2"><string>x</string></array>
        """)).hosts.first
    #expect(lost?.notes.count == 2)
    #expect(lost?.notes.first?.contains("Session:bastion") == true)
    let fine = try SecureCRTImport.parse(session("<string name=\"Firewall Name\">None</string><array name=\"Port Forward Table V2\"/>")).hosts.first
    #expect(fine?.notes.isEmpty == true)
}
