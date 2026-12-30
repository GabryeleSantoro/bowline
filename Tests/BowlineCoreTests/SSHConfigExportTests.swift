import Foundation
import Testing
@testable import BowlineCore

private let env = Launch.baseEnvironment(ProcessInfo.processInfo.environment)

private func write(_ text: String) throws -> URL {
    let file = try tempDir().appending(path: "config")
    try Data(text.utf8).write(to: file)
    return file
}

private func aliases(_ v: VaultData) -> [String] {
    SSHConfigExport.render(v).text.split(separator: "\n").filter { $0.hasPrefix("Host ") }.map { String($0.dropFirst(5)) }
}

/// A host two hops away that inherits its user and port from a group.
private func chained() -> VaultData {
    let g = HostGroup(label: "g", settings: .init(port: 2222, username: "deploy"))
    let one = Host(label: "hop one", address: "h1"), two = Host(label: "hop two", address: "h2", settings: .init(username: "x"))
    return VaultData(hosts: [Host(label: "web", address: "10.0.0.5", groupID: g.id, settings: .init(jumpHostIDs: [one.id, two.id])), one, two],
                     groups: [g])
}

@Test func aliasesAreSafeAndUnique() {
    let v = VaultData(hosts: [("My Server", "a"), ("My Server", "b"), ("-x", "c"), ("*", "10.0.0.9"), ("", "h")]
        .map { Host(label: $0.0, address: $0.1) })
    #expect(aliases(v) == ["My-Server", "My-Server-2", "x", "10.0.0.9", "h"])
}

@Test func suffixedAliasDoesNotCollide() {
    let names = aliases(VaultData(hosts: ["a", "a-2", "a"].map { Host(label: $0, address: "h") }))
    #expect(Set(names).count == 3)
}

@Test func sshReadsItBack() async throws {
    let file = try write(SSHConfigExport.render(chained()).text)
    let out = try await Tool.run("/usr/bin/ssh", ["-G", "-F", file.path, "web"], environment: env).checked().stdout
    let lines = out.split(separator: "\n").map(String.init)
    for expected in ["hostname 10.0.0.5", "user deploy", "port 2222", "proxyjump hop-one,hop-two"] {
        #expect(lines.contains(expected), "\(expected)")
    }
}

@Test func proxyBecomesProxyCommand() throws {
    let v = VaultData(hosts: [Host(label: "a", address: "a", settings: .init(proxy: "socks5://px:1080", forwardAgent: true))])
    let text = SSHConfigExport.render(v).text
    #expect(text.contains("  " + (try SSHConfig.proxyCommand("socks5://px:1080")) + "\n"))
    #expect(text.contains("  ForwardAgent yes\n"))
}

@Test func sshExportHasNoSecretsOrInjectedLines() {
    let key = SSHKey(label: "k\nProxyCommand evil", privateKey: "PRIVATE-HALF", publicKey: "ssh-ed25519 AAAA", passphrase: "phr4se")
    let v = VaultData(hosts: [Host(label: "a\nProxyCommand evil", address: "a", settings: .init(password: "s3cret", keyID: key.id))], keys: [key])
    let text = SSHConfigExport.render(v).text
    for secret in ["s3cret", "PRIVATE-HALF", "phr4se"] { #expect(!text.contains(secret)) }
    #expect(text.contains("# Key: k ProxyCommand evil\n"))
    #expect(!text.split(whereSeparator: \.isNewline).contains { $0.trimmingCharacters(in: .whitespaces).hasPrefix("ProxyCommand") })
}

@Test func unusableHostsAreSkipped() {
    let t = Host(label: "t", address: "t", settings: .init(transport: .telnet))
    let via = Host(label: "via t", address: "v", settings: .init(jumpHostIDs: [t.id]))
    let v = VaultData(hosts: [Host(label: "via via", address: "w", settings: .init(jumpHostIDs: [via.id])), t, Host(label: "bad", address: "a b"), via,
                              Host(label: "m", address: "m", settings: .init(transport: .mosh))])
    #expect(aliases(v) == ["m"])
    #expect(SSHConfigExport.render(v).skipped.map(\.name) == ["t", "bad", "via t", "via via"])
}

@Test func sshConfigRoundTrip() async throws {
    let v = chained()
    let file = try write(SSHConfigExport.render(v).text)
    let p = try await SSHConfigImport.load(config: file, sshDir: file.deletingLastPathComponent(), environment: env)
    var w = VaultData()
    w.apply(p, selected: Set(p.hosts.map(\.id)))
    for (a, b) in zip(v.hosts.map { v.resolve($0) }, w.hosts.map { w.resolve($0) }) {
        #expect(a.address == b.address && a.port == b.port && a.username == b.username)
        #expect(a.jumps.map(\.connection.address) == b.jumps.map(\.connection.address))
    }
    #expect(w.hosts.count == 3)
}

@Test func aliasNoneIsNotUsed() {
    #expect(aliases(VaultData(hosts: [Host(label: "none", address: "h")])) == ["none-2"]) // `ProxyJump none` means no jump host
}

@Test func lostProxyIsReported() {
    let j = Host(label: "j", address: "j")
    let v = VaultData(hosts: [j, Host(label: "a", address: "a", settings: .init(jumpHostIDs: [j.id], proxy: "socks5://px:1080"))])
    #expect(aliases(v) == ["j", "a"])
    #expect(SSHConfigExport.render(v).skipped.map(\.name) == ["a"])
}
