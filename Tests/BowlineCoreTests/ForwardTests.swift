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

@Test func forwardsRoundTripThroughTheVault() throws {
    var v = VaultData()
    v.forwards = [PortForward(label: "web", kind: .remote, hostID: UUID(), bindPort: 9000, destinationHost: "localhost",
                              destinationPort: 3000, autoStart: true)]
    #expect(try JSONDecoder().decode(VaultData.self, from: JSONEncoder().encode(v)) == v)
}
