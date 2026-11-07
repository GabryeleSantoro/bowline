import Foundation
import Testing
@testable import BowlineCore

private let ed = "AAAAC3NzaC1lZDI1NTE5AAAAIOMqqnkVzrm0SdG6UOoqKLsabgH5C9okWi0dh2l9GKJl"
private let fixture = """
    # comment
    example.com,10.0.0.1 ssh-ed25519 \(ed)

    |1|F1E1KeoE/eEWhi10WpGv4OdiO6Y=|3988QV0VE8wmZL7suNrYQLITLCg= ssh-rsa AAAAB3NzaC1yc2EAAAADAQABAAABAQ
    [db.local]:2222 ecdsa-sha2-nistp256 AAAAE2VjZHNhLXNoYTItbmlzdHAyNTY=
    @cert-authority *.corp ssh-ed25519 \(ed)
    malformed

    """

@Test func parsesEntries() {
    let entries = KnownHosts.parse(fixture)
    #expect(entries.map(\.id) == [1, 3, 4, 5])
    #expect(entries[0].hosts == "example.com,10.0.0.1" && entries[0].keyType == "ssh-ed25519" && entries[0].key == ed)
    #expect(entries[0].fingerprint == KeyTool.fingerprint("ssh-ed25519 \(ed)"))
    #expect(entries[1].isHashed && !entries[0].isHashed)
    #expect(entries[3].marker == "@cert-authority" && entries[3].hosts == "*.corp")
    #expect(entries[0].marker == nil)
}

@Test func targets() {
    let byID = Dictionary(uniqueKeysWithValues: KnownHosts.parse(fixture).map { ($0.id, $0) })
    #expect(byID[1]?.target == KnownHostTarget(address: "example.com", port: nil))
    #expect(byID[4]?.target == KnownHostTarget(address: "db.local", port: 2222))
    #expect(byID[3]?.target == nil) // hashed
    #expect(byID[5]?.target == nil) // marker
}

@Test func removingKeepsOtherLinesVerbatim() {
    var lines = fixture.split(separator: "\n", omittingEmptySubsequences: false)
    lines.remove(at: 4)
    #expect(KnownHosts.removing([4], from: fixture) == lines.joined(separator: "\n"))
    #expect(KnownHosts.removing([4], from: fixture).hasSuffix("malformed\n"))
}

@Test func mergingAddsOnlyNewEntries() {
    let new = "new.host ssh-ed25519 \(ed) laptop"
    let merged = KnownHosts.merging(fixture + new + "\n# other comment\nbroken line\n", into: fixture)
    #expect(merged.added == 1)
    #expect(merged.text == fixture + new + "\n")
    #expect(KnownHosts.merging(new, into: "a b c") == ("a b c\n" + new + "\n", 1))
    #expect(KnownHosts.merging(new, into: "") == (new + "\n", 1))
    #expect(KnownHosts.merging(fixture, into: fixture) == (fixture, 0))
}
