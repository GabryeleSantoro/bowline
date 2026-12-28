import Foundation
import Testing
@testable import BowlineCore

/// A throwaway unprivileged sshd on 127.0.0.1 that accepts keys listed in `authorized_keys`
/// and certificates signed by its own CA. Nothing outside its temp dir is touched.
final class TestServer {
    let dir = URL(filePath: "/tmp/bwk-\(UUID().uuidString.prefix(8).lowercased())") // short: sockets live under it
    private(set) var port = 0
    let paths: RuntimePaths
    private var sshd = Process()

    init() async throws {
        paths = RuntimePaths(support: dir.appending(path: "support"), run: dir.appending(path: "run"))
        try paths.prepare()
        for name in ["host_key", "ca"] {
            _ = try await Tool.run("/usr/bin/ssh-keygen", ["-q", "-t", "ed25519", "-N", "", "-f", file(name)], environment: [:]).checked()
        }
        FileManager.default.createFile(atPath: file("authorized_keys"), contents: nil)
        for _ in 0..<20 where try await start(port: Int.random(in: 20000...40000)) { return }
        try? FileManager.default.removeItem(at: dir)
        throw ToolError(message: "sshd did not start")
    }

    /// False if sshd could not listen, e.g. because a parallel test's server has the port. Its pid file is what says
    /// it is listening: a connection to the port could just as well reach that other server.
    private func start(port: Int) async throws -> Bool {
        self.port = port
        try """
            Port \(port)
            ListenAddress 127.0.0.1
            HostKey \(file("host_key"))
            PidFile \(file("sshd.pid"))
            AuthorizedKeysFile \(file("authorized_keys"))
            TrustedUserCAKeys \(file("ca.pub"))
            PasswordAuthentication no
            KbdInteractiveAuthentication no
            UsePAM no
            StrictModes no
            GatewayPorts clientspecified
            Subsystem sftp /usr/libexec/sftp-server

            """.write(toFile: file("sshd_config"), atomically: true, encoding: .utf8)
        let hostKey = try String(contentsOfFile: file("host_key.pub"), encoding: .utf8)
        try "[127.0.0.1]:\(port) \(KeyTool.publicKeyFields(hostKey))\n".write(to: paths.knownHosts, atomically: true, encoding: .utf8)

        sshd = Process()
        sshd.executableURL = URL(filePath: "/usr/sbin/sshd")
        sshd.arguments = ["-D", "-e", "-f", file("sshd_config")]
        sshd.standardOutput = FileHandle.nullDevice
        FileManager.default.createFile(atPath: file("sshd.log"), contents: nil)
        sshd.standardError = FileHandle(forWritingAtPath: file("sshd.log"))
        try sshd.run()
        for _ in 0..<250 where sshd.isRunning {
            if FileManager.default.fileExists(atPath: file("sshd.pid")) { return true }
            try await Task.sleep(for: .milliseconds(20))
        }
        sshd.terminate()
        return false
    }

    func file(_ name: String) -> String { dir.appending(path: name).path }

    func authorize(_ publicKey: String) throws {
        let h = try FileHandle(forWritingTo: URL(filePath: file("authorized_keys")))
        try h.seekToEnd()
        try h.write(contentsOf: Data((publicKey + "\n").utf8))
        try h.close()
    }

    func certificate(for publicKey: String) async throws -> String {
        try publicKey.write(toFile: file("user.pub"), atomically: true, encoding: .utf8)
        _ = try await Tool.run("/usr/bin/ssh-keygen", ["-q", "-s", file("ca"), "-I", "t", "-n", NSUserName(), "-V", "+1h", file("user.pub")],
                               environment: [:]).checked()
        return try String(contentsOfFile: file("user-cert.pub"), encoding: .utf8)
    }

    /// Runs `echo OK` the way a Bowline session would; askpass always fails, so any prompt fails the login.
    func login(_ key: SSHKey, jumps: [JumpHop] = []) async throws -> ToolResult {
        let conf = try writeConfig(key, jumps: jumps)
        return try await Tool.run("/usr/bin/ssh", ["-F", conf.path, "bowline-t", "echo", "OK"], environment: [
            "SSH_ASKPASS": "/usr/bin/false", "SSH_ASKPASS_REQUIRE": "force", "PATH": "/usr/bin:/bin", "HOME": dir.path,
        ])
    }

    /// `t.conf` with the host `bowline-t`: this server, signing in with `key` through the agent at `paths.agentSocket`.
    func writeConfig(_ key: SSHKey, jumps: [JumpHop] = []) throws -> URL {
        try KeyTool.writePublicFiles(for: key, paths: paths)
        let conf = paths.sessionsDir.appending(path: "t.conf")
        let c = ResolvedConnection(address: "127.0.0.1", port: port, username: NSUserName(), password: nil, key: key, jumps: jumps)
        try SSHConfig.render(c, alias: "bowline-t", paths: paths).write(to: conf, atomically: true, encoding: .utf8)
        return conf
    }

    func stop() {
        // The ControlMaster (and its sshd-session) would otherwise linger for ControlPersist's 60 s.
        let exit = Process()
        exit.executableURL = URL(filePath: "/usr/bin/ssh")
        exit.arguments = ["-F", paths.sessionsDir.appending(path: "t.conf").path, "-O", "exit", "bowline-t"]
        exit.standardOutput = FileHandle.nullDevice
        exit.standardError = FileHandle.nullDevice
        if (try? exit.run()) != nil { waitBriefly(exit) }
        sshd.terminate()
        waitBriefly(sshd)
        try? FileManager.default.removeItem(at: dir)
    }
}

/// `waitUntilExit`, but at most 5 s: it once waited forever on an sshd that had already exited, and cleanup must not
/// hang the whole run.
private func waitBriefly(_ p: Process) {
    let deadline = Date.now + 5
    while p.isRunning, .now < deadline { usleep(5000) }
}

func generatedKey() async throws -> SSHKey {
    let k = try await KeyTool.generate(.ed25519, comment: "t", environment: askpass("pw"))
    return SSHKey(label: "t", privateKey: k.privateKey, publicKey: k.publicKey, passphrase: "pw")
}

@Test func keyOnlyHostConnectsWithoutPrompt() async throws {
    let server = try await TestServer()
    defer { server.stop() }
    let key = try await generatedKey()
    try server.authorize(key.publicKey)
    let agent = try await SSHAgent.start(socket: server.paths.agentSocket.path)
    defer { agent.stop() }
    try await agent.add(privateKey: key.privateKey, environment: askpass("pw"))
    let r = try await server.login(key)
    #expect(r.stdout == "OK\n", "ssh failed: \(r.stderr)")
}

@Test func certificateOnlyHostConnectsWithoutPrompt() async throws {
    let server = try await TestServer()
    defer { server.stop() }
    var key = try await generatedKey() // deliberately not in authorized_keys
    let agent = try await SSHAgent.start(socket: server.paths.agentSocket.path)
    defer { agent.stop() }
    try await agent.add(privateKey: key.privateKey, environment: askpass("pw"))
    #expect(try await server.login(key).status != 0) // without the certificate the server refuses
    key.certificate = try await server.certificate(for: key.publicKey)
    let r = try await server.login(key)
    #expect(r.stdout == "OK\n", "ssh failed: \(r.stderr)")
}

/// M4 acceptance: a two-hop chain (this sshd → this sshd → this sshd) signs in three times, all through the agent.
@Test func twoHopChainReachesHost() async throws {
    let server = try await TestServer()
    defer { server.stop() }
    let key = try await generatedKey()
    try server.authorize(key.publicKey)
    let agent = try await SSHAgent.start(socket: server.paths.agentSocket.path)
    defer { agent.stop() }
    try await agent.add(privateKey: key.privateKey, environment: askpass("pw"))
    let hop = ResolvedConnection(address: "127.0.0.1", port: server.port, username: NSUserName(), password: nil, key: key)
    let r = try await server.login(key, jumps: [JumpHop(hostID: UUID(), connection: hop), JumpHop(hostID: UUID(), connection: hop)])
    #expect(r.stdout == "OK\n", "ssh failed: \(r.stderr)")
    let log = try String(contentsOfFile: server.file("sshd.log"), encoding: .utf8)
    #expect(log.components(separatedBy: "Accepted publickey").count - 1 == 3, "sshd log:\n\(log)")
}

/// M5: the SFTP subsystem over ssh rides the session's ControlMaster, so the server sees one sign-in.
@Test func sftpOverSSHReusesTheSession() async throws {
    let server = try await TestServer()
    defer { server.stop() }
    let key = try await generatedKey()
    try server.authorize(key.publicKey)
    let agent = try await SSHAgent.start(socket: server.paths.agentSocket.path)
    defer { agent.stop() }
    try await agent.add(privateKey: key.privateKey, environment: askpass("pw"))
    #expect(try await server.login(key).stdout == "OK\n")
    let spec = Launch.sftp(configFile: server.paths.sessionsDir.appending(path: "t.conf"), alias: "bowline-t",
                           askpass: AskpassEnv(executable: "/usr/bin/false", socket: "/nonexistent", token: "t"),
                           base: ["PATH": "/usr/bin:/bin", "HOME": server.dir.path])
    let sftp = try await SFTPClient.start(spec.executable, spec.args, environment: spec.environment)
    defer { sftp.close() }
    #expect(try await sftp.stat(try await sftp.home()).isDirectory)
    let log = try String(contentsOfFile: server.file("sshd.log"), encoding: .utf8)
    #expect(log.components(separatedBy: "Accepted publickey").count - 1 == 1, "sshd log:\n\(log)")
}

@Test func writesPublicFilesAndDropsStaleCertificate() throws {
    let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir) }
    let paths = RuntimePaths(support: dir.appending(path: "s"), run: dir.appending(path: "r"))
    try paths.prepare()
    var key = SSHKey(label: "k", privateKey: "P", publicKey: "ssh-ed25519 AAAA", certificate: "ssh-ed25519-cert-v01@openssh.com AAAA")
    try KeyTool.writePublicFiles(for: key, paths: paths)
    #expect(try String(contentsOf: paths.publicKeyFile(for: key.id), encoding: .utf8) == "ssh-ed25519 AAAA\n")
    #expect(try String(contentsOf: paths.certificateFile(for: key.id), encoding: .utf8) == "ssh-ed25519-cert-v01@openssh.com AAAA\n")
    let mode = try FileManager.default.attributesOfItem(atPath: paths.publicKeyFile(for: key.id).path)[.posixPermissions] as? Int
    #expect(mode == 0o600)
    key.certificate = nil
    try KeyTool.writePublicFiles(for: key, paths: paths)
    #expect(!FileManager.default.fileExists(atPath: paths.certificateFile(for: key.id).path))
}
