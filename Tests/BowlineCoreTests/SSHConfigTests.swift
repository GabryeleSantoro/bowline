import Foundation
import Testing
@testable import BowlineCore

private let paths = RuntimePaths(support: URL(filePath: "/Users/al/Library/Application Support/Bowline"),
                                 run: URL(filePath: "/Users/al/.bowline/run"))

private func render(address: String = "example.com", port: Int = 22, user: String? = "root") throws -> String {
    try SSHConfig.render(.init(address: address, port: port, username: user, password: "s3cret"), alias: "bowline-a", paths: paths)
}

@Test func rendersCoreOptions() throws {
    let s = try render(port: 2222)
    #expect(s.hasPrefix("Host bowline-a\n"))
    #expect(s.contains("  HostName example.com\n  Port 2222\n  User root\n"))
    #expect(!s.contains("s3cret"))
    #expect(s.contains("  ControlPath \"/Users/al/.bowline/run/cm/%C\"\n"))
    #expect(s.contains("  UserKnownHostsFile \"/Users/al/Library/Application Support/Bowline/known_hosts\" \"~/.ssh/known_hosts\"\n"))
    #expect(s.contains("  StrictHostKeyChecking ask\n"))
}

@Test func omitsUserWhenUnset() throws {
    #expect(try !render(user: nil).contains("User "))
}

@Test(arguments: ["bad\nProxyCommand evil", "a b", "a\"b", "a'b", "a%b", "a#b", "", "a\tb"])
func rejectsUnsafeUsername(_ u: String) {
    #expect(throws: ConfigError.invalid(field: "username")) { try render(user: u) }
}

@Test(arguments: ["ex ample.com", "a\nb", "-oProxyCommand=x", "", "a\"b", "host;rm"])
func rejectsUnsafeAddress(_ a: String) {
    #expect(throws: ConfigError.invalid(field: "address")) { try render(address: a) }
}

@Test(arguments: [0, 65536, -1])
func rejectsBadPort(_ p: Int) {
    #expect(throws: ConfigError.invalid(field: "port")) { try render(port: p) }
}

@Test(arguments: [("fe80::1%en0", "fe80::1%en0"), ("[::1]", "::1"), ("10.0.0.5", "10.0.0.5"), ("db.example.com", "db.example.com")])
func sshResolvesRenderedConfig(_ input: String, _ expected: String) throws {
    let file = FileManager.default.temporaryDirectory.appending(path: "cfg-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: file) }
    try render(address: input, port: 2200, user: "deploy").write(to: file, atomically: true, encoding: .utf8)

    let p = Process()
    p.executableURL = URL(filePath: "/usr/bin/ssh")
    p.arguments = ["-G", "-F", file.path, "bowline-a"]
    let out = Pipe()
    p.standardOutput = out
    p.standardError = Pipe()
    try p.run()
    let text = String(decoding: out.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
    p.waitUntilExit()
    var opts: [String: String] = [:]
    for line in text.split(separator: "\n") {
        let parts = line.split(separator: " ", maxSplits: 1)
        if parts.count == 2, opts[String(parts[0])] == nil { opts[String(parts[0])] = String(parts[1]) }
    }
    #expect(p.terminationStatus == 0)
    #expect(opts["hostname"] == expected)
    #expect(opts["port"] == "2200")
    #expect(opts["user"] == "deploy")
    #expect(opts["serveraliveinterval"] == "30")
    #expect(opts["controlpersist"] == "60")
}

@Test func sshLaunchCarriesAskpassEnvButNoSecrets() {
    let spec = Launch.ssh(configFile: URL(filePath: "/r/s.conf"), alias: "bowline-a",
                          askpass: .init(executable: "/A/Bowline", socket: "/r/askpass.sock", token: "t"),
                          base: ["HOME": "/Users/al"])
    #expect(spec.executable == "/usr/bin/ssh")
    #expect(spec.args == ["-F", "/r/s.conf", "bowline-a"])
    #expect(spec.environment["SSH_ASKPASS"] == "/A/Bowline")
    #expect(spec.environment["SSH_ASKPASS_REQUIRE"] == "force")
    #expect(spec.environment["BOWLINE_ASKPASS_SOCK"] == "/r/askpass.sock")
    #expect(spec.environment["BOWLINE_ASKPASS_TOKEN"] == "t")
    #expect(spec.environment["TERM"] == "xterm-256color")
    #expect(spec.environment["HOME"] == "/Users/al")
}

@Test func baseEnvironmentKeepsAllowListAndDefaults() {
    let e = Launch.baseEnvironment(["HOME": "/h", "SECRET_TOKEN": "s", "PATH": "/bin", "BOWLINE_ASKPASS_SOCK": "x"])
    #expect(e["SECRET_TOKEN"] == nil)
    #expect(e["BOWLINE_ASKPASS_SOCK"] == nil)
    #expect(e["LANG"] == "en_US.UTF-8")
    #expect(e["PATH"] == "/bin")
    #expect(Launch.baseEnvironment([:])["PATH"] == "/usr/bin:/bin:/usr/sbin:/sbin")
}

@Test func localShellIsLoginShell() {
    let spec = Launch.localShell("/bin/zsh", base: ["HOME": "/h"])
    #expect(spec.executable == "/bin/zsh")
    #expect(spec.execName == "-zsh")
    #expect(spec.environment["TERM"] == "xterm-256color")
    #expect(spec.environment["SSH_ASKPASS"] == nil)
}

private let certKey = SSHKey(id: UUID(uuidString: "6F9619FF-8B86-D011-B42D-00C04FC964AB")!, label: "k", privateKey: "PRIVATE",
                              publicKey: "ssh-ed25519 AAAA", certificate: "ssh-ed25519-cert-v01@openssh.com AAAA")
private let keyFile = "/Users/al/Library/Application Support/Bowline/keys/6f9619ff-8b86-d011-b42d-00c04fc964ab"

@Test func rendersAgentIdentity() throws {
    let c = ResolvedConnection(address: "h", port: 22, username: "u", password: nil, key: certKey)
    let s = try SSHConfig.render(c, alias: "bowline-a", paths: paths)
    #expect(s.contains("""
          User u
          IdentityAgent "/Users/al/.bowline/run/agent.sock"
          IdentityFile "\(keyFile).pub"
          CertificateFile "\(keyFile)-cert.pub"
          IdentitiesOnly yes

        """))
    #expect(!s.contains("PRIVATE"))

    var plain = c
    plain.key?.certificate = nil
    let noCert = try SSHConfig.render(plain, alias: "bowline-a", paths: paths)
    #expect(noCert.contains("IdentityFile") && !noCert.contains("CertificateFile"))

    let noKey = try render()
    #expect(!noKey.contains("Identit") && !noKey.contains("CertificateFile"))
}

@Test func sshResolvesKeyOptions() throws {
    let file = FileManager.default.temporaryDirectory.appending(path: "cfg-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: file) }
    let c = ResolvedConnection(address: "h", port: 22, username: "u", password: nil, key: certKey)
    try SSHConfig.render(c, alias: "bowline-a", paths: paths).write(to: file, atomically: true, encoding: .utf8)
    let p = Process()
    p.executableURL = URL(filePath: "/usr/bin/ssh")
    p.arguments = ["-G", "-F", file.path, "bowline-a"]
    let out = Pipe()
    p.standardOutput = out
    p.standardError = Pipe()
    try p.run()
    let text = String(decoding: out.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
    p.waitUntilExit()
    let lines = text.split(separator: "\n").map(String.init)
    #expect(p.terminationStatus == 0)
    #expect(lines.contains("identityagent /Users/al/.bowline/run/agent.sock"))
    #expect(lines.contains("identityfile \(keyFile).pub"))
    #expect(lines.contains("certificatefile \(keyFile)-cert.pub"))
    #expect(lines.contains("identitiesonly yes"))
}

@Test func aliasIsLowercasedUUID() {
    let id = UUID(uuidString: "6F9619FF-8B86-D011-B42D-00C04FC964FF")!
    #expect(SSHConfig.alias(for: id) == "bowline-6f9619ff-8b86-d011-b42d-00c04fc964ff")
}
