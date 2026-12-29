import Foundation
import Testing
@testable import BowlineCore

private func session(_ name: String, _ values: String) -> String {
    "[HKEY_CURRENT_USER\\Software\\SimonTatham\\PuTTY\\Sessions\\\(name)]\n\(values)\n\n"
}

private func reg(_ sessions: String...) -> String {
    "Windows Registry Editor Version 5.00\n\n" + session("", "").replacingOccurrences(of: "Sessions\\]", with: "Sessions]") + sessions.joined()
}

private let sample = session("my%20server", """
    "HostName"="admin@10.0.0.1"
    "PortNumber"=dword:00000016
    "Protocol"="ssh"
    """)

@Test func decodesUTF16AndCP1252() throws {
    let text = reg(session("caf\u{E9}", "\"HostName\"=\"h\"")).replacingOccurrences(of: "\n", with: "\r\n")
    var utf16 = Data([0xFF, 0xFE])
    utf16.append(try #require(text.data(using: .utf16LittleEndian)))
    let expected = text.replacingOccurrences(of: "\r\n", with: "\n")
    #expect(ImportFile.decode(utf16) == expected)
    #expect(ImportFile.decode(Data(text.utf8)) == expected)
    #expect(ImportFile.decode(Data([0xEF, 0xBB, 0xBF]) + Data(text.utf8)) == expected)
    #expect(ImportFile.decode(try #require(text.data(using: .windowsCP1252))) == expected)
    #expect(!ImportFile.decode(utf16).unicodeScalars.contains("\r"))
}

@Test func parsesSession() throws {
    let h = try #require(PuTTYImport.parse(reg(sample)).hosts.first)
    #expect(h.label == "my server" && h.address == "10.0.0.1" && h.username == "admin" && h.port == 22 && h.transport == .ssh)
    #expect(h.notes.isEmpty)
}

@Test func userNameValueWins() {
    let p = PuTTYImport.parse(reg(session("a", "\"HostName\"=\"x@h\"\n\"UserName\"=\"root\"\n\"AgentFwd\"=dword:00000001")))
    #expect(p.hosts.first?.username == "root")
    #expect(p.hosts.first?.address == "h")
    #expect(p.hosts.first?.forwardAgent == true)
}

@Test func skipsDefaultsAndSerial() {
    let p = PuTTYImport.parse(reg(session("Default%20Settings", "\"HostName\"=\"\""),
                                  session("com", "\"Protocol\"=\"serial\"\n\"HostName\"=\"\""), session("empty", "\"HostName\"=\"\"")))
    #expect(p.hosts.isEmpty)
    #expect(p.skipped.map(\.name) == ["com", "empty"])
}

@Test func parsesProxyAndForwards() throws {
    let h = try #require(PuTTYImport.parse(reg(session("a", """
        "HostName"="h"
        "ProxyMethod"=dword:00000002
        "ProxyHost"="px"
        "ProxyPort"=dword:00000438
        "PortForwardings"="L8080=localhost:80,4R127.0.0.1:9000=h:1,D1080="
        """))).hosts.first)
    #expect(h.proxy == "socks5://px:1080")
    #expect(h.forwards.compactMap { try? $0.argument() } == [["-L", "8080:localhost:80"], ["-R", "127.0.0.1:9000:h:1"], ["-D", "1080"]])
    #expect(h.notes.isEmpty)
}

@Test func unusedProxyIsIgnoredAndUnsupportedOneNoted() {
    let p = PuTTYImport.parse(reg(session("a", "\"HostName\"=\"h\"\n\"ProxyMethod\"=dword:00000000\n\"ProxyHost\"=\"proxy\""),
                                  session("b", "\"HostName\"=\"h\"\n\"ProxyMethod\"=dword:00000005")))
    #expect(p.hosts.map(\.proxy) == [nil, nil])
    #expect(p.hosts.map(\.notes.count) == [0, 1])
}

@Test func unescapesStrings() {
    let p = PuTTYImport.parse(reg(session("a", "\"HostName\"=\"h\"\n\"PublicKeyFile\"=\"C:\\\\keys\\\\a.ppk\"")))
    #expect(p.hosts.first?.notes.count == 1)
    #expect(p.hosts.first?.notes.first?.contains("C:\\keys\\a.ppk") == true)
}

@Test func detectsFormats() throws {
    #expect(try ImportFile.parse(Data(reg(sample).utf8)).hosts.first?.label == "my server")
    #expect(try ImportFile.parse(Data("Label,Host\na,b\n".utf8)).hosts.first?.label == "a")
    let error = #expect(throws: ToolError.self) { try ImportFile.parse(Data("hello".utf8)) }
    #expect(error?.message.hasPrefix("Bowline can't read this file.") == true)
    #expect(throws: ToolError.self) { try ImportFile.parse(Data(count: ImportFile.maxBytes + 1)) }
}
