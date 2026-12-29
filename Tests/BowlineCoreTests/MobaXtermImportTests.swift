import Foundation
import Testing
@testable import BowlineCore

private let sample = #"web= #109#0%10.0.0.1%22%root%%-1%-1%%bast__PIPE__b2%22__PIPE__2200%adm__PIPE__%0%0%0%_CurrentDrive_:\k.ppk%%-1%0%0%0%%1080%%0%0%1#MobaFont%10#0# #-1"#

private func file(_ lines: String...) -> String { "[Bookmarks]\nSubRep=\nImgNum=42\n" + lines.joined(separator: "\n") + "\n" }

@Test func parsesSSHSession() throws {
    let p = MobaXtermImport.parse(file(sample))
    let h = try #require(p.hosts.first)
    #expect(h.label == "web" && h.address == "10.0.0.1" && h.port == 22 && h.username == "root" && h.groupPath.isEmpty)
    #expect(h.notes.count == 1)
    #expect(h.notes.first?.contains(#"C:\k.ppk"#) == true)
    let hops = h.jumps.compactMap { id in p.hosts.first { $0.id == id } }
    #expect(hops.map(\.address) == ["bast", "b2"])
    #expect(hops.map(\.port) == [22, 2200])
    #expect(hops.map(\.username) == ["adm", nil])
}

@Test func foldersNest() {
    let p = MobaXtermImport.parse(file("a=#109#0%a%22%") + "[Bookmarks_1]\nSubRep=Prod\\Web\nImgNum=41\nb=#109#0%b%22%\n")
    #expect(p.hosts.map(\.groupPath) == [[], ["Prod", "Web"]])
}

@Test func defaultUserIsNil() {
    #expect(MobaXtermImport.parse(file("a=#109#0%a%22%<default>%")).hosts.first?.username == nil)
}

@Test func mobaProxyOnlyWhenTypeIsSet() {
    let fields = "%%%%%%%%%%%%%%%" // indexes 4 to 18, empty
    let p = MobaXtermImport.parse(file("a=#109#0%a%22%u\(fields)%0%px%1080%", "b=#109#0%b%22%u\(fields)%2%px%1081%"))
    #expect(p.hosts.map(\.proxy) == [nil, "socks5://px:1081"])
}

@Test func rdpIsSkipped() {
    let p = MobaXtermImport.parse(file("win=#91#4%10.0.0.9%3389%"))
    #expect(p.hosts.isEmpty)
    #expect(p.skipped == [SkippedImport(name: "win", reason: "Session type 4 is not supported")])
}

@Test func mobaTelnetParses() {
    let h = MobaXtermImport.parse(file("t=#98#1%sw%23%")).hosts.first
    #expect(h?.transport == .telnet && h?.port == 23)
}

@Test func shortLineDoesNotCrash() {
    let p = MobaXtermImport.parse(file("x=#109#0%h", "y=#109#", "z="))
    #expect(p.hosts.map(\.address) == ["h"])
    #expect(p.hosts.first?.port == nil)
    #expect(p.skipped.map(\.name) == ["y", "z"])
}

@Test func sharedGatewayIsOneHost() {
    let via = "%%-1%-1%%bast%22%adm%"
    let p = MobaXtermImport.parse(file("a=#109#0%a%22%u\(via)", "b=#109#0%b%22%u\(via)", "jump=#109#0%bast%22%adm%"))
    #expect(p.hosts.map(\.label) == ["a", "b", "jump"]) // the gateway is the session that already describes it
    #expect(p.hosts[0].jumps == [p.hosts[2].id] && p.hosts[1].jumps == [p.hosts[2].id])
    let q = MobaXtermImport.parse(file("a=#109#0%a%22%u\(via)", "b=#109#0%b%22%u\(via)"))
    #expect(q.hosts.map(\.label) == ["a", "b", "adm@bast"])
}

@Test func otherSectionsIgnored() {
    let p = MobaXtermImport.parse("[Passwords]\nroot@h=s3cret\n" + file("a=#109#0%a%22%") + "[Misc]\nx=#109#0%x%22%\n")
    #expect(p.hosts.map(\.label) == ["a"])
    #expect(p.skipped.isEmpty)
}

@Test func mobaCRLFFileDetected() throws {
    let p = try ImportFile.parse(Data(("[Misc]\n" + file(sample)).replacingOccurrences(of: "\n", with: "\r\n").utf8))
    #expect(p.hosts.map(\.address) == ["10.0.0.1", "bast", "b2"])
}
