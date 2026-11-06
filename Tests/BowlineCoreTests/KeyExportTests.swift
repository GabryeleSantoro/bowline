import Foundation
import Testing
@testable import BowlineCore

private let key = "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIOMqqnkVzrm0SdG6UOoqKLsabgH5C9okWi0dh2l9GKJl"

/// Runs the remote command locally, the way sshd hands it to the user's shell.
private func export(_ path: String = KeyExport.defaultPath, home: URL) async throws {
    _ = try await Tool.run("/bin/sh", ["-c", KeyExport.remoteCommand], stdin: KeyExport.input(path: path, publicKey: key),
                           environment: ["HOME": home.path, "PATH": "/usr/bin:/bin"]).checked()
}

private func mode(_ url: URL) throws -> Int? {
    try FileManager.default.attributesOfItem(atPath: url.path)[.posixPermissions] as? Int
}

@Test func createsSshDirAndFile() async throws {
    let home = try tempDir(); defer { try? FileManager.default.removeItem(at: home) }
    try await export(home: home)
    let file = home.appending(path: ".ssh/authorized_keys")
    #expect(try String(contentsOf: file, encoding: .utf8) == key + "\n")
    #expect(try mode(home.appending(path: ".ssh")) == 0o700)
    #expect(try mode(file) == 0o600)
}

@Test func secondExportIsANoOp() async throws {
    let home = try tempDir(); defer { try? FileManager.default.removeItem(at: home) }
    try await export(home: home)
    try await export(home: home)
    #expect(try String(contentsOf: home.appending(path: ".ssh/authorized_keys"), encoding: .utf8) == key + "\n")
}

@Test func appendsOnANewLine() async throws {
    let home = try tempDir(); defer { try? FileManager.default.removeItem(at: home) }
    let file = home.appending(path: ".ssh/authorized_keys")
    try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
    try "ssh-rsa AAAA old".write(to: file, atomically: true, encoding: .utf8)
    try await export(home: home)
    #expect(try String(contentsOf: file, encoding: .utf8) == "ssh-rsa AAAA old\n" + key + "\n")
}

@Test func customAbsolutePath() async throws {
    let home = try tempDir(); defer { try? FileManager.default.removeItem(at: home) }
    let file = home.appending(path: "a/b/keys")
    try await export(file.path, home: home)
    #expect(try String(contentsOf: file, encoding: .utf8) == key + "\n")
}

@Test(arguments: ["", "a\nb", "-x"])
func rejectsBadPath(_ p: String) {
    #expect(throws: ConfigError.invalid(field: "path")) { try KeyExport.input(path: p, publicKey: key) }
}

@Test func rejectsMultilineKey() {
    #expect(throws: ConfigError.invalid(field: "publicKey")) { try KeyExport.input(path: "~/x", publicKey: key + "\n" + key) }
}

@Test func commandHasNoUserDataOrQuotes() {
    let c = KeyExport.remoteCommand
    #expect(c.hasPrefix("sh -c '") && c.hasSuffix("'"))
    #expect(!c.dropFirst(7).dropLast().contains("'"))
}
