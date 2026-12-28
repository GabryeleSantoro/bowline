import Foundation
import Synchronization
import Testing
@testable import BowlineCore

// MARK: Rule → ssh argument

@Test(arguments: [
    (PortForward(kind: .local, bindPort: 8080, destinationHost: "localhost", destinationPort: 80), ["-L", "8080:localhost:80"]),
    (PortForward(kind: .local, bindAddress: "0.0.0.0", bindPort: 8080, destinationHost: "db.internal", destinationPort: 5432),
     ["-L", "0.0.0.0:8080:db.internal:5432"]),
    (PortForward(kind: .remote, bindPort: 9000, destinationHost: "127.0.0.1", destinationPort: 3000), ["-R", "9000:127.0.0.1:3000"]),
    (PortForward(kind: .dynamic, bindPort: 1080), ["-D", "1080"]),
    (PortForward(kind: .dynamic, bindAddress: "127.0.0.1", bindPort: 1080, destinationHost: "ignored", destinationPort: 0),
     ["-D", "127.0.0.1:1080"]),
    // IPv6 needs brackets, since ssh splits the argument on ':'. Already-bracketed input is accepted too.
    (PortForward(kind: .local, bindAddress: "::1", bindPort: 8080, destinationHost: "[fe80::1]", destinationPort: 80),
     ["-L", "[::1]:8080:[fe80::1]:80"]),
])
func rendersForwardArgument(rule: PortForward, expected: [String]) throws {
    #expect(try rule.argument() == expected)
}

@Test(arguments: [
    PortForward(kind: .local, bindPort: 0, destinationHost: "h", destinationPort: 80),
    PortForward(kind: .local, bindPort: 70000, destinationHost: "h", destinationPort: 80),
    PortForward(kind: .local, bindPort: 8080, destinationHost: "h", destinationPort: 0),
    PortForward(kind: .remote, bindPort: 8080, destinationHost: "", destinationPort: 80),
    PortForward(kind: .local, bindPort: 8080, destinationHost: "a b", destinationPort: 80),
    PortForward(kind: .local, bindPort: 8080, destinationHost: "-oProxyCommand=x", destinationPort: 80),
    PortForward(kind: .dynamic, bindAddress: "a:b:c]", bindPort: 1080),
])
func rejectsInvalidForward(rule: PortForward) {
    #expect(throws: ConfigError.self) { try rule.argument() }
}

@Test func decodesVaultWithoutForwards() throws {
    let json = #"{"version":1,"groups":[],"hosts":[],"keys":[],"identities":[]}"#
    let v = try JSONDecoder().decode(VaultData.self, from: Data(json.utf8))
    #expect(v.forwards.isEmpty)
}

// MARK: Launch, port check, backoff

@Test func forwardLaunchSpecRunsSSHWithoutSessionOrMaster() throws {
    let askpass = AskpassEnv(executable: "/A/Bowline", socket: "/r/a.sock", token: "t")
    let rule = PortForward(kind: .local, bindPort: 8080, destinationHost: "localhost", destinationPort: 80)
    let spec = try Launch.forward(configFile: URL(filePath: "/r/f.conf"), alias: "bowline-a", rule: rule, askpass: askpass,
                                  base: ["PATH": "/usr/bin"])
    #expect(spec.executable == "/usr/bin/ssh")
    #expect(spec.args == ["-F", "/r/f.conf", "-N", "-o", "ExitOnForwardFailure=yes", "-o", "ControlPath=none",
                          "-o", "LogLevel=VERBOSE", "-L", "8080:localhost:80", "bowline-a"])
    #expect(spec.environment["SSH_ASKPASS_REQUIRE"] == "force" && spec.environment["TERM"] == nil)
}

/// A listening TCP socket on 127.0.0.1 and the port the kernel gave it.
func loopbackListener(reuseAddress: Bool = false) throws -> (fd: Int32, port: Int) {
    let fd = socket(AF_INET, SOCK_STREAM, 0)
    var on: Int32 = 1
    if reuseAddress { setsockopt(fd, SOL_SOCKET, SO_REUSEADDR, &on, socklen_t(MemoryLayout<Int32>.size)) }
    var addr = sockaddr_in()
    addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
    addr.sin_family = sa_family_t(AF_INET)
    addr.sin_addr.s_addr = inet_addr("127.0.0.1")
    var len = socklen_t(MemoryLayout<sockaddr_in>.size)
    let ok = withUnsafeMutablePointer(to: &addr) {
        $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
            bind(fd, $0, len) == 0 && listen(fd, 16) == 0 && getsockname(fd, $0, &len) == 0
        }
    }
    guard ok else { close(fd); throw POSIXError(.EADDRINUSE) }
    return (fd, Int(UInt16(bigEndian: addr.sin_port)))
}

/// Our own listeners (and ssh's) set SO_REUSEADDR; a port held either way counts as taken.
@Test(arguments: [false, true])
func portCheckSeesATakenPort(reuseAddress: Bool) throws {
    let (fd, port) = try loopbackListener(reuseAddress: reuseAddress)
    #expect(!PortCheck.isFree(address: "127.0.0.1", port: port))
    close(fd)
    // A child process that a parallel test is spawning right now holds a copy of `fd` for a moment (about 2 ms).
    let deadline = Date.now + 2
    while !PortCheck.isFree(address: "127.0.0.1", port: port), .now < deadline { usleep(1000) }
    #expect(PortCheck.isFree(address: "127.0.0.1", port: port))
}

@Test func reconnectBacksOffThenGivesUp() {
    var retries = 0
    var delays = [Reconnect.delay(ranFor: 60, retries: &retries)] // dropped after running a while
    for _ in 0..<8 { delays.append(Reconnect.delay(ranFor: 1, retries: &retries)) } // each retry fails fast
    #expect(delays == [1, 2, 4, 8, 16, 30, 30, 30, nil])
}

@Test func reconnectSkipsAFirstFastFailure() {
    var retries = 0
    #expect(Reconnect.delay(ranFor: 2, retries: &retries) == nil) // wrong password, port taken: not a drop
    retries = 5
    #expect(Reconnect.delay(ranFor: 30, retries: &retries) == 1) // up for a while again: count starts over
}

@Test func forwardsRoundTripThroughTheVault() throws {
    var v = VaultData()
    v.forwards = [PortForward(label: "web", kind: .remote, hostID: UUID(), bindPort: 9000, destinationHost: "localhost",
                              destinationPort: 3000, autoStart: true)]
    #expect(try JSONDecoder().decode(VaultData.self, from: JSONEncoder().encode(v)) == v)
}

// MARK: Over the throwaway sshd (spec §7 M6 acceptance)

/// A port nothing listens on right now.
private func freePort() throws -> Int {
    let (fd, port) = try loopbackListener()
    close(fd)
    return port
}

/// Answers every connection on 127.0.0.1 with `HTTP/1.0 200 OK` and the body `bowline-ok`.
private final class Responder: @unchecked Sendable {
    let port: Int
    private let source: any DispatchSourceRead

    init() throws {
        let (fd, port) = try loopbackListener()
        self.port = port
        source = DispatchSource.makeReadSource(fileDescriptor: fd, queue: DispatchQueue(label: "responder"))
        source.setEventHandler {
            let c = accept(fd, nil, nil)
            guard c >= 0 else { return }
            var on: Int32 = 1
            setsockopt(c, SOL_SOCKET, SO_NOSIGPIPE, &on, socklen_t(MemoryLayout<Int32>.size))
            var request = [UInt8](repeating: 0, count: 4096)
            _ = read(c, &request, request.count)
            let reply = Array("HTTP/1.0 200 OK\r\nContent-Length: 10\r\n\r\nbowline-ok".utf8)
            _ = write(c, reply, reply.count)
            close(c)
        }
        source.setCancelHandler { close(fd) }
        source.resume()
    }

    func stop() { source.cancel() }
}

/// What a `ForwardProcess` has reported so far.
private struct Reported: Sendable {
    var authenticated = false
    var exited = false
    var code: Int32?
    var reason: String?
}

/// The throwaway sshd with a key in a fresh agent; runs forwards against it.
private final class ForwardServer: @unchecked Sendable {
    let server: TestServer
    let agent: SSHAgent
    let config: URL
    let reported = Mutex(Reported())

    init() async throws {
        server = try await TestServer()
        let key = try await generatedKey()
        try server.authorize(key.publicKey)
        agent = try await SSHAgent.start(socket: server.paths.agentSocket.path)
        try await agent.add(privateKey: key.privateKey, environment: askpass("pw"))
        config = try server.writeConfig(key)
    }

    /// Askpass always fails, so a prompt would end the forward.
    func start(_ rule: PortForward) throws -> ForwardProcess {
        let spec = try Launch.forward(configFile: config, alias: "bowline-t", rule: rule,
                                      askpass: AskpassEnv(executable: "/usr/bin/false", socket: "/nonexistent", token: "t"),
                                      base: ["PATH": "/usr/bin:/bin", "HOME": server.dir.path])
        return try ForwardProcess.start(spec, onAuthenticated: { self.reported.withLock { $0.authenticated = true } },
                                        onExit: { code, reason in
                                            self.reported.withLock { $0.exited = true; $0.code = code; $0.reason = reason }
                                        })
    }

    func wait(until done: (Reported) -> Bool) async throws -> Reported {
        for _ in 0..<200 {
            let r = reported.withLock { $0 }
            if done(r) { return r }
            try await Task.sleep(for: .milliseconds(50))
        }
        throw ToolError(message: "timed out; sshd log:\n" + ((try? String(contentsOfFile: server.file("sshd.log"), encoding: .utf8)) ?? ""))
    }

    func stop() {
        agent.stop()
        server.stop()
    }
}

/// curl, retrying while ssh is still opening its listener.
private func curl(_ args: [String]) async throws -> String {
    try await Tool.run("/usr/bin/curl", ["-s", "--max-time", "5", "--retry", "5", "--retry-connrefused", "--retry-max-time", "5"] + args,
                       environment: [:]).stdout
}

@Test func localForwardCarriesAnHTTPRequest() async throws {
    let f = try await ForwardServer(); defer { f.stop() }
    let web = try Responder(); defer { web.stop() }
    let port = try freePort()
    let forward = try f.start(PortForward(kind: .local, bindPort: port, destinationHost: "127.0.0.1", destinationPort: web.port))
    defer { forward.stop() }
    #expect(try await f.wait { $0.authenticated || $0.exited }.authenticated)
    #expect(try await curl(["http://127.0.0.1:\(port)/"]) == "bowline-ok")
    forward.stop()
    _ = try await f.wait(until: \.exited)
    #expect(PortCheck.isFree(address: "127.0.0.1", port: port))
}

@Test func dynamicForwardIsASocksProxy() async throws {
    let f = try await ForwardServer(); defer { f.stop() }
    let web = try Responder(); defer { web.stop() }
    let port = try freePort()
    let forward = try f.start(PortForward(kind: .dynamic, bindPort: port))
    defer { forward.stop() }
    #expect(try await f.wait { $0.authenticated || $0.exited }.authenticated)
    #expect(try await curl(["--socks5-hostname", "127.0.0.1:\(port)", "http://127.0.0.1:\(web.port)/"]) == "bowline-ok")
}

@Test func remoteForwardReachesThisMac() async throws {
    let f = try await ForwardServer(); defer { f.stop() }
    let web = try Responder(); defer { web.stop() }
    let port = try freePort() // on the "server", which is this Mac too
    let forward = try f.start(PortForward(kind: .remote, bindPort: port, destinationHost: "127.0.0.1", destinationPort: web.port))
    defer { forward.stop() }
    #expect(try await f.wait { $0.authenticated || $0.exited }.authenticated)
    #expect(try await curl(["http://127.0.0.1:\(port)/"]) == "bowline-ok")
}

@Test func takenRemotePortEndsTheForward() async throws {
    let f = try await ForwardServer(); defer { f.stop() }
    let (fd, port) = try loopbackListener(); defer { close(fd) }
    let forward = try f.start(PortForward(kind: .remote, bindAddress: "127.0.0.1", bindPort: port,
                                          destinationHost: "127.0.0.1", destinationPort: 9))
    defer { forward.stop() }
    let end = try await f.wait(until: \.exited)
    #expect(end.authenticated)
    #expect(end.code == 255)
    #expect(end.reason?.contains("remote port forwarding failed") == true, "\(end.reason ?? "nil")")
}
