import Foundation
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
