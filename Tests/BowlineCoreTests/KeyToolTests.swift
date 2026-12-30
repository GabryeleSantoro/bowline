import Foundation
import Testing
@testable import BowlineCore

/// Environment whose askpass answers every prompt with `answer`, or cancels (exit 1) when nil.
func askpass(_ answer: String?) throws -> [String: String] {
    var exe = "/usr/bin/false"
    if let answer {
        let dir = FileManager.default.temporaryDirectory.appending(path: "askpass-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let script = dir.appending(path: "askpass.sh")
        try "#!/bin/sh\necho '\(answer)'\n".write(to: script, atomically: true, encoding: .utf8)
        chmod(script.path, 0o700)
        exe = script.path
    }
    return ["SSH_ASKPASS": exe, "SSH_ASKPASS_REQUIRE": "force", "PATH": "/usr/bin:/bin"]
}

func shortSocket() -> String { "/tmp/bwt-\(UUID().uuidString.prefix(8)).sock" }

func tempDir() throws -> URL {
    let dir = FileManager.default.temporaryDirectory.appending(path: "bwt-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
    return dir
}

private let expectedPrefix: [KeyKind: String] = [
    .ed25519: "ssh-ed25519 ", .ecdsa256: "ecdsa-sha2-nistp256 ", .ecdsa384: "ecdsa-sha2-nistp384 ",
    .ecdsa521: "ecdsa-sha2-nistp521 ", .rsa3072: "ssh-rsa ", .rsa4096: "ssh-rsa ",
]

@Test(arguments: KeyKind.allCases)
func generatesEncryptedKeys(_ kind: KeyKind) async throws {
    let k = try await KeyTool.generate(kind, comment: "t", environment: askpass("pw"))
    #expect(k.privateKey.hasPrefix("-----BEGIN OPENSSH PRIVATE KEY-----"))
    #expect(KeyTool.isEncrypted(k.privateKey))
    #expect(k.publicKey.hasPrefix(expectedPrefix[kind]!))
    #expect(k.publicKey.split(separator: " ").count == 2)
}

@Test func generateRefusesUnencryptedResult() async throws {
    // A cancelled askpass makes ssh-keygen fall back to an empty passphrase.
    await #expect(throws: ToolError(message: "generated key was not encrypted")) {
        try await KeyTool.generate(.ed25519, comment: "t", environment: askpass(nil))
    }
}

@Test func publicKeyOfEncryptedKey() async throws {
    let k = try await KeyTool.generate(.ed25519, comment: "t", environment: askpass("pw"))
    let pub = try await KeyTool.publicKey(of: k.privateKey, scratchSocket: shortSocket(), environment: askpass("pw"))
    #expect(pub == k.publicKey)
}

@Test func encryptedKeyWithoutPassphraseFailsFast() async throws {
    let k = try await KeyTool.generate(.ed25519, comment: "t", environment: askpass("pw"))
    let start = ContinuousClock.now
    await #expect(throws: ToolError(message: "Wrong or missing passphrase.")) {
        try await KeyTool.publicKey(of: k.privateKey, scratchSocket: shortSocket(), environment: askpass(nil))
    }
    #expect(ContinuousClock.now - start < .seconds(5))
}

@Test func importsPEMWithCRLF() async throws {
    let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir) }
    let file = dir.appending(path: "p")
    _ = try await Tool.run("/usr/bin/ssh-keygen", ["-q", "-t", "rsa", "-b", "2048", "-m", "PEM", "-N", "", "-f", file.path],
                           environment: [:]).checked()
    let pem = try String(contentsOf: file, encoding: .utf8)
    #expect(pem.hasPrefix("-----BEGIN RSA PRIVATE KEY-----"))
    #expect(!KeyTool.isEncrypted(pem))
    let pasted = "  " + pem.replacingOccurrences(of: "\n", with: "\r\n") + "\n\n"
    let pub = try await KeyTool.publicKey(of: pasted, scratchSocket: shortSocket(), environment: askpass(nil))
    let expected = try String(contentsOf: file.appendingPathExtension("pub"), encoding: .utf8)
        .split(separator: " ").prefix(2).joined(separator: " ")
    #expect(pub == expected)
}

@Test func fingerprintMatchesSshKeygen() async throws {
    let k = try await KeyTool.generate(.ed25519, comment: "t", environment: askpass("pw"))
    let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir) }
    let file = dir.appending(path: "k.pub")
    try k.publicKey.write(to: file, atomically: true, encoding: .utf8)
    let out = try await Tool.run("/usr/bin/ssh-keygen", ["-lf", file.path], environment: [:]).checked().stdout
    #expect(KeyTool.fingerprint(k.publicKey) == String(out.split(separator: " ")[1]))
    #expect(KeyTool.fingerprint("ssh-ed25519 not*base64") == nil)
}

@Test func certificateValidation() {
    #expect(KeyTool.isValidCertificate("ssh-ed25519-cert-v01@openssh.com AAAAIHNzaC1lZDI1NTE5 user\n"))
    #expect(!KeyTool.isValidCertificate("ssh-ed25519 AAAAC3NzaC1lZDI1NTE5"))
    #expect(!KeyTool.isValidCertificate("ssh-ed25519-cert-v01@openssh.com AAAA\nssh-ed25519-cert-v01@openssh.com AAAA"))
    #expect(!KeyTool.isValidCertificate("ssh-ed25519-cert-v01@openssh.com not*base64"))
}

@Test func agentAddsListsAndRemoves() async throws {
    let k = try await KeyTool.generate(.ed25519, comment: "t", environment: askpass("pw"))
    let agent = try await SSHAgent.start(socket: shortSocket())
    defer { agent.stop() }
    try await agent.add(privateKey: k.privateKey, environment: askpass("pw"))
    #expect(try await agent.publicKeys() == [k.publicKey])
    let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir) }
    let pubFile = dir.appending(path: "k.pub")
    try k.publicKey.write(to: pubFile, atomically: true, encoding: .utf8)
    try await agent.remove(publicKeyFile: pubFile.path)
    #expect(try await agent.publicKeys() == [])
}

@Test func embeddedPublicKeyOfEncryptedKey() async throws {
    let k = try await KeyTool.generate(.ed25519, comment: "t", environment: askpass("pw"))
    #expect(KeyTool.embeddedPublicKey(k.privateKey) == k.publicKey)
    #expect(KeyTool.embeddedPublicKey(k.privateKey.replacingOccurrences(of: "\n", with: "\r\n")) == k.publicKey)
}

@Test func embeddedPublicKeyRejectsJunk() async throws {
    let k = try await KeyTool.generate(.ed25519, comment: "t", environment: askpass("pw"))
    let cut = k.privateKey.split(separator: "\n").prefix(2).joined(separator: "\n")
    for junk in ["", "-----BEGIN RSA PRIVATE KEY-----\nAAAA\n-----END RSA PRIVATE KEY-----", cut, "-----BEGIN OPENSSH PRIVATE KEY-----\n!!\n"] {
        #expect(KeyTool.embeddedPublicKey(junk) == nil)
    }
}
