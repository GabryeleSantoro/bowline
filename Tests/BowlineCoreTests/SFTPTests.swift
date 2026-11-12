import Foundation
import Synchronization
import Testing
@testable import BowlineCore

/// The local `sftp-server` on pipes, started in `dir`: the same protocol ssh's subsystem speaks.
private func sftpServer(_ dir: URL) async throws -> SFTPClient {
    try await SFTPClient.start("/usr/libexec/sftp-server", ["-d", dir.path], environment: [:])
}

private final class Counter: Sendable {
    let value = Mutex(0)
    func add(_ n: Int) { value.withLock { $0 += n } }
    var total: Int { value.withLock { $0 } }
}

@Test func sftpFileOperations() async throws {
    let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir) }
    let sftp = try await sftpServer(dir); defer { sftp.close() }
    let home = try await sftp.home()
    #expect(home == "/private" + dir.resolvingSymlinksInPath().path) // sftp-server resolves /var → /private/var

    try await sftp.mkdir(home + "/a")
    let f = try await sftp.openHandle(home + "/a/x.txt", write: true, mode: 0o600)
    try await sftp.write(f, at: 0, Data("hello".utf8))
    try await sftp.closeHandle(f)
    let entries = try await sftp.list(home + "/a")
    #expect(entries.map(\.name) == ["x.txt"])
    #expect(entries.first?.attributes.size == 5)
    #expect(entries.first?.attributes.modeString == "-rw-------")
    #expect(try await sftp.stat(home + "/a").isDirectory)

    try await sftp.chmod(home + "/a/x.txt", mode: 0o640)
    #expect(try await sftp.stat(home + "/a/x.txt").permissions == 0o640)
    try await sftp.rename(home + "/a/x.txt", to: home + "/a/y.txt")
    try await sftp.mkdir(home + "/a/z")
    await #expect(throws: SFTPError.self) { try await sftp.rename(home + "/a/y.txt", to: home + "/a/z") }
    await #expect(throws: SFTPError(code: SFTPError.noSuchFile, message: "No such file")) { try await sftp.stat(home + "/nope") }

    // Deleting a folder removes a symlink inside it, never what the link points at.
    let outside = dir.appending(path: "outside")
    try FileManager.default.createDirectory(at: outside, withIntermediateDirectories: true)
    try Data("keep".utf8).write(to: outside.appending(path: "keep.txt"))
    try FileManager.default.createSymbolicLink(atPath: dir.appending(path: "a/z/link").path, withDestinationPath: outside.path)
    try await sftp.delete(home + "/a", isDirectory: true)
    #expect(try await sftp.list(home).map(\.name) == ["outside"])
    #expect(FileManager.default.fileExists(atPath: outside.appending(path: "keep.txt").path))
}

/// A folder (an odd-sized file, an empty file, an empty subfolder) goes up and comes back byte for byte.
@Test func sftpTransfersRoundTrip() async throws {
    let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir) }
    let sftp = try await sftpServer(dir); defer { sftp.close() }
    let src = dir.appending(path: "src")
    try FileManager.default.createDirectory(at: src.appending(path: "sub/empty"), withIntermediateDirectories: true)
    let big = Data((0..<(3 * 1024 * 1024 + 123)).map { _ in UInt8.random(in: 0...255) })
    try big.write(to: src.appending(path: "big.bin"))
    try Data().write(to: src.appending(path: "sub/none.txt"))
    try Data("hi".utf8).write(to: src.appending(path: "sub/small.txt"))

    let local = LocalVolume()
    let plan = try await Transfer.plan(local, src.path)
    #expect(plan.map(\.path) == ["", "big.bin", "sub", "sub/empty", "sub/none.txt", "sub/small.txt"])
    let up = Counter()
    try await Transfer.run(plan, from: local, src.path, to: sftp, try await sftp.home() + "/up") { up.add($0) }
    #expect(up.total == big.count + 2)

    let back = dir.appending(path: "back")
    let down = Counter()
    try await Transfer.run(try await Transfer.plan(sftp, dir.path + "/up"), from: sftp, dir.path + "/up", to: local, back.path) { down.add($0) }
    #expect(down.total == up.total)
    #expect(try Data(contentsOf: back.appending(path: "big.bin")) == big)
    #expect(try Data(contentsOf: back.appending(path: "sub/small.txt")) == Data("hi".utf8))
    #expect(FileManager.default.fileExists(atPath: back.appending(path: "sub/empty").path))
}

@Test func sftpCancelledTransferLeavesNoPartialFile() async throws {
    let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir) }
    let sftp = try await sftpServer(dir); defer { sftp.close() }
    let src = dir.appending(path: "big.bin")
    FileManager.default.createFile(atPath: src.path, contents: nil)
    let h = try FileHandle(forWritingTo: src)
    try h.truncate(atOffset: 256 * 1024 * 1024) // sparse: fast to read
    try h.close()
    let local = LocalVolume()
    let plan = try await Transfer.plan(local, src.path)
    let copied = Counter()
    let task = Task { try await Transfer.run(plan, from: local, src.path, to: sftp, dir.path + "/copy.bin") { copied.add($0) } }
    while copied.total == 0 { try await Task.sleep(for: .milliseconds(1)) }
    task.cancel()
    await #expect(throws: CancellationError.self) { try await task.value }
    #expect(copied.total < 256 * 1024 * 1024)
    #expect(!FileManager.default.fileExists(atPath: dir.path + "/copy.bin"))
}

/// Lengths come from the server; a lying one must fail the reply, not crash or allocate gigabytes.
@Test func sftpReaderRejectsTruncatedReplies() {
    var short = Reader(Data([0, 0, 0, 9, 0x61]))
    #expect(throws: SFTPError.self) { try short.string() }
    var huge = Reader(Data([0xFF, 0xFF, 0xFF, 0xFF]))
    #expect(throws: SFTPError.self) { try huge.bytes() }
    var attrs = Reader(Data([0, 0, 0, 0x0D, 0, 0, 0])) // SIZE|PERMISSIONS|TIMES flags, no fields
    #expect(throws: SFTPError.self) { try attrs.attrs() }
}

@Test func keepBothNames() {
    #expect(RemotePath.uniqueName("a.txt", taken: []) == "a.txt")
    #expect(RemotePath.uniqueName("a.txt", taken: ["a.txt", "a (1).txt"]) == "a (2).txt")
    #expect(RemotePath.uniqueName(".bashrc", taken: [".bashrc"]) == ".bashrc (1)")
    #expect(RemotePath.uniqueName("dir", taken: ["dir"]) == "dir (1)")
    #expect(RemotePath.parent("/a/b") == "/a")
    #expect(RemotePath.parent("/a") == "/")
    #expect(RemotePath.join("/", "a") == "/a")
    #expect(RemotePath.join("", "a") == "a")
}

@Test func remoteNamesCannotLeaveTheFolder() {
    for bad in ["", ".", "..", "../x", "a/../../.zshrc", "/etc/passwd", "x\0"] { #expect(!RemotePath.isSafeName(bad), "\(bad)") }
    for good in ["a", ".bashrc", "..hidden", "a b", "naïve.txt"] { #expect(RemotePath.isSafeName(good), "\(good)") }
}

/// ssh refusing to sign in exits before the handshake: `start` must fail with its last stderr line, not hang.
@Test func sftpStartFailsWithSSHError() async throws {
    await #expect(throws: SFTPError(code: 7, message: "u@h: Permission denied (publickey).")) {
        try await SFTPClient.start("/bin/sh", ["-c", "echo 'u@h: Permission denied (publickey).' >&2; exit 255"], environment: [:])
    }
    await #expect(throws: SFTPError.self) { try await SFTPClient.start("/usr/bin/false", [], environment: [:]) }
}
