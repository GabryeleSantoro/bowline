import CryptoKit
import Foundation
import Testing
@testable import BowlineCore

private struct Fixture {
    let dir = FileManager.default.temporaryDirectory.appending(path: "vault-\(UUID().uuidString)")
    let key = SymmetricKey(size: .bits256)
    var file: URL { dir.appending(path: "vault.sealed") }
    var backup: URL { dir.appending(path: "vault.sealed.bak") }

    init() { try! FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true) }
    func store(key: SymmetricKey? = nil) -> VaultStore { VaultStore(fileURL: file, backupURL: backup, key: key ?? self.key) }
    func cleanup() { try? FileManager.default.removeItem(at: dir) }
}

private let sample = VaultData(hosts: [Host(label: "prod-web", address: "10.0.0.1", settings: .init(password: "hunter2"))])

@Test func missingFileLoadsEmpty() throws {
    let f = Fixture(); defer { f.cleanup() }
    #expect(try f.store().load() == VaultData())
}

@Test func roundTrip() throws {
    let f = Fixture(); defer { f.cleanup() }
    try f.store().save(sample)
    #expect(try f.store().load() == sample)
}

@Test func fileIsNotPlaintext() throws {
    let f = Fixture(); defer { f.cleanup() }
    try f.store().save(sample)
    let raw = try Data(contentsOf: f.file)
    #expect(raw.range(of: Data("hunter2".utf8)) == nil)
    #expect(raw.range(of: Data("prod-web".utf8)) == nil)
}

@Test func tamperedFileThrowsAndIsUntouched() throws {
    let f = Fixture(); defer { f.cleanup() }
    try f.store().save(sample)
    var raw = try Data(contentsOf: f.file)
    raw[raw.count - 1] ^= 0xFF
    try raw.write(to: f.file)
    #expect(throws: VaultError.corrupt) { try f.store().load() }
    #expect(try Data(contentsOf: f.file) == raw)
}

@Test func wrongKeyThrows() throws {
    let f = Fixture(); defer { f.cleanup() }
    try f.store().save(sample)
    #expect(throws: VaultError.corrupt) { try f.store(key: SymmetricKey(size: .bits256)).load() }
}

@Test func saveKeepsPreviousAsBackup() throws {
    let f = Fixture(); defer { f.cleanup() }
    try f.store().save(sample)
    try f.store().save(VaultData())
    let previous = VaultStore(fileURL: f.backup, backupURL: f.dir.appending(path: "unused"), key: f.key)
    #expect(try previous.load() == sample)
    #expect(try f.store().load() == VaultData())
}

@Test func decodesM1VaultWithoutKeys() throws {
    let json = #"{"version":1,"groups":[],"hosts":[{"id":"6F9619FF-8B86-D011-B42D-00C04FC964FF","label":"a","address":"a.com","tags":[],"settings":{"port":2222}}]}"#
    let v = try JSONDecoder().decode(VaultData.self, from: Data(json.utf8))
    #expect(v.hosts.count == 1 && v.hosts[0].settings.port == 2222 && v.hosts[0].settings.keyID == nil)
    #expect(v.keys.isEmpty && v.identities.isEmpty)
}
