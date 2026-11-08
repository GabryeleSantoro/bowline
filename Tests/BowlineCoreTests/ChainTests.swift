import Foundation
import Testing
@testable import BowlineCore

private let paths = RuntimePaths(support: URL(filePath: "/Users/al/Library/Application Support/Bowline"),
                                 run: URL(filePath: "/Users/al/.bowline/run"))

/// `ssh -G` for one alias of a rendered config, as option → value (first value wins, like ssh).
private func resolved(_ config: String, _ alias: String) throws -> [String: String] {
    let file = FileManager.default.temporaryDirectory.appending(path: "cfg-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: file) }
    try config.write(to: file, atomically: true, encoding: .utf8)
    let p = Process()
    p.executableURL = URL(filePath: "/usr/bin/ssh")
    p.arguments = ["-G", "-F", file.path, alias]
    let out = Pipe()
    p.standardOutput = out
    p.standardError = Pipe()
    try p.run()
    let text = String(decoding: out.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
    p.waitUntilExit()
    #expect(p.terminationStatus == 0)
    var opts: [String: String] = [:]
    for line in text.split(separator: "\n") {
        let parts = line.split(separator: " ", maxSplits: 1)
        if parts.count == 2, opts[String(parts[0])] == nil { opts[String(parts[0])] = String(parts[1]) }
    }
    return opts
}

@Test func resolvesInheritedChainWithHopsOwnSettings() {
    let bastion = Host(label: "bastion", address: "b.example", settings: .init(port: 2200, username: "jump", password: "jp",
                                                                                 jumpHostIDs: [UUID()])) // its own chain is ignored
    let g = HostGroup(label: "prod", settings: .init(jumpHostIDs: [bastion.id], proxy: "socks5://p:1080", forwardAgent: true))
    let web = Host(label: "web", address: "10.0.0.5", groupID: g.id)
    let direct = Host(label: "db", address: "10.0.0.6", groupID: g.id, settings: .init(jumpHostIDs: []))
    let selfHop = Host(label: "s", address: "s", settings: .init(jumpHostIDs: [UUID(), bastion.id]))
    let v = VaultData(hosts: [bastion, web, direct, selfHop], groups: [g])

    let r = v.resolve(web)
    #expect(r.jumps.map(\.hostID) == [bastion.id])
    #expect(r.jumps[0].connection == ResolvedConnection(address: "b.example", port: 2200, username: "jump", password: "jp"))
    #expect(r.proxy == "socks5://p:1080" && r.forwardAgent)
    #expect(r.chain.map(\.address) == ["b.example", "10.0.0.5"])
    #expect(v.resolve(direct).jumps.isEmpty)
    #expect(v.resolve(selfHop).jumps.map(\.hostID) == [bastion.id]) // dangling ids dropped
}

@Test func telnetDefaultsToPort23() {
    let g = HostGroup(label: "switches", settings: .init(transport: .telnet))
    let a = Host(label: "a", address: "a", groupID: g.id)
    let b = Host(label: "b", address: "b", groupID: g.id, settings: .init(port: 2323))
    let v = VaultData(hosts: [a, b], groups: [g])
    #expect(v.resolve(a).transport == .telnet && v.resolve(a).port == 23)
    #expect(v.resolve(b).port == 2323)
    #expect(VaultData().resolve(Host(label: "c", address: "c")).transport == .ssh)
}

@Test func rendersChainThroughProxyJump() throws {
    let hop1 = JumpHop(hostID: UUID(), connection: .init(address: "bastion", port: 2200, username: "j", password: nil,
                                                         proxy: "http://proxy.corp:3128"))
    let hop2 = JumpHop(hostID: UUID(), connection: .init(address: "gw", port: 22, username: "g", password: nil))
    let target = ResolvedConnection(address: "10.0.0.5", port: 22, username: "root", password: nil,
                                    jumps: [hop1, hop2], proxy: "socks5://ignored:1", forwardAgent: true)
    let config = try SSHConfig.render(target, alias: "bowline-t", paths: paths)

    let t = try resolved(config, "bowline-t")
    #expect(t["proxyjump"] == "\(hop1.alias),\(hop2.alias)")
    #expect(t["proxycommand"] == nil)
    #expect(t["forwardagent"] == "/Users/al/.bowline/run/agent.sock")
    #expect(t["controlmaster"] == "auto")

    let first = try resolved(config, hop1.alias)
    #expect(first["hostname"] == "bastion" && first["port"] == "2200" && first["user"] == "j")
    #expect(first["proxycommand"] == "/usr/bin/nc -X connect -x proxy.corp:3128 %h %p")
    #expect(first["controlmaster"] == "false")
    #expect(first["forwardagent"] == "no")

    let second = try resolved(config, hop2.alias)
    #expect(second["hostname"] == "gw" && second["proxycommand"] == nil && second["proxyjump"] == nil)
}

@Test func rendersProxyWithoutChain() throws {
    let c = ResolvedConnection(address: "h", port: 22, username: nil, password: nil, proxy: "socks5://127.0.0.1:9050")
    let o = try resolved(SSHConfig.render(c, alias: "bowline-t", paths: paths), "bowline-t")
    #expect(o["proxycommand"] == "/usr/bin/nc -X 5 -x 127.0.0.1:9050 %h %p")
    #expect(o["forwardagent"] == "no")
}

@Test(arguments: [("socks5://h:1080", "-X 5 -x h:1080"), ("SOCKS4://h", "-X 4 -x h:1080"), ("http://h", "-X connect -x h:8080"),
                  ("socks5://[fe80::1%en0]:1080", "-X 5 -x [fe80::1%%en0]:1080")])
func proxyCommands(_ url: String, _ expected: String) throws {
    #expect(try SSHConfig.proxyCommand(url) == "ProxyCommand /usr/bin/nc \(expected) %h %p")
}

@Test(arguments: ["socks5://user:pw@h:1080", "ftp://h:21", "h:1080", "socks5://h:0", "socks5://-oX:1", "socks5://h:1/path",
                  "socks5://h\nProxyCommand evil:1", ""])
func rejectsBadProxies(_ url: String) {
    #expect(!SSHConfig.isValidProxy(url))
    let c = ResolvedConnection(address: "h", port: 22, username: nil, password: nil, proxy: url)
    #expect(throws: ConfigError.invalid(field: "proxy")) { try SSHConfig.render(c, alias: "a", paths: paths) }
}

@Test func policyAnswersEachHopsPasswordOnce() {
    let hop = JumpHop(hostID: UUID(), connection: .init(address: "bastion", port: 22, username: "j", password: "jp"))
    var p = AutoAnswerPolicy(connection: .init(address: "web", port: 22, username: "root", password: "wp", jumps: [hop]))
    #expect(p.autoAnswer(.password(user: "j", host: "bastion")) == "jp")
    #expect(p.autoAnswer(.password(user: "root", host: "web")) == "wp")
    #expect(p.autoAnswer(.password(user: "j", host: "bastion")) == nil) // asked again: the stored one was wrong
    #expect(AutoAnswerPolicy.link(in: [hop.connection], user: "j", host: "BASTION") == 0)
}

@Test func moshAndVerboseLaunchSpecs() {
    let askpass = AskpassEnv(executable: "/A/Bowline", socket: "/r/a.sock", token: "t")
    let mosh = Launch.mosh("/opt/homebrew/bin/mosh", configFile: URL(filePath: "/r/it's.conf"), alias: "bowline-a",
                           askpass: askpass, base: ["PATH": "/usr/bin:/bin"])
    #expect(mosh.args == ["--ssh=/usr/bin/ssh -F '/r/it'\\''s.conf'", "--", "bowline-a"])
    #expect(mosh.environment["PATH"] == "/opt/homebrew/bin:/usr/bin:/bin")
    #expect(mosh.environment["SSH_ASKPASS_REQUIRE"] == "force")

    let v = Launch.ssh(configFile: URL(filePath: "/r/s.conf"), alias: "bowline-a", askpass: askpass, base: [:], verbose: true)
    #expect(v.args == ["-v", "-F", "/r/s.conf", "bowline-a"])

    let telnet = Launch.bridge("/A/Bowline", ["--telnet", "h", "23"], base: [:])
    #expect(telnet.args == ["--telnet", "h", "23"] && telnet.environment["SSH_ASKPASS"] == nil)
}
