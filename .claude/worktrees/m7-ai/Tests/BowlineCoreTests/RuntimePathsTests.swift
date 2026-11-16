import Foundation
import Testing
@testable import BowlineCore

@Test func shortHomeUsesDotBowline() {
    let p = RuntimePaths.make(home: URL(filePath: "/Users/al"), support: URL(filePath: "/s"), uid: 501)
    #expect(p.run.path == "/Users/al/.bowline/run")
    #expect(p.askpassSocket.path == "/Users/al/.bowline/run/askpass.sock")
    #expect(p.controlDir.path == "/Users/al/.bowline/run/cm")
    #expect(p.vault.path == "/s/vault.sealed")
    #expect(p.vaultBackup.path == "/s/vault.sealed.bak")
}

@Test func longHomeFallsBackToTmp() {
    let home = URL(filePath: "/Users/" + String(repeating: "x", count: 40))
    let p = RuntimePaths.make(home: home, support: URL(filePath: "/s"), uid: 501)
    #expect(p.run.path == "/tmp/bowline-501")
}

@Test func prepareCreatesPrivateDirs() throws {
    let root = FileManager.default.temporaryDirectory.appending(path: "rp-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: root) }
    let p = RuntimePaths(support: root.appending(path: "support"), run: root.appending(path: "run"))
    try p.prepare()
    try p.prepare() // idempotent
    for dir in [p.support, p.run, p.controlDir, p.sessionsDir] {
        let mode = try FileManager.default.attributesOfItem(atPath: dir.path)[.posixPermissions] as? Int
        #expect(mode == 0o700, "\(dir.path)")
    }
}
