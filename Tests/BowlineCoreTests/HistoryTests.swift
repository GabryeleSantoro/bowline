import CryptoKit
import XCTest
@testable import BowlineCore

final class HistoryTests: XCTestCase {
    func testRecordDedupesAndBumpsCount() {
        var h = HistoryStore()
        h.record("ls", scope: "a", now: Date(timeIntervalSince1970: 1))
        h.record("ls", scope: "a", now: Date(timeIntervalSince1970: 2))
        let e = h.entries(scope: "a")
        XCTAssertEqual(e.count, 1)
        XCTAssertEqual(e[0].count, 2)
        XCTAssertEqual(e[0].lastUsed, Date(timeIntervalSince1970: 2))
    }

    func testLeadingSpaceNotRecorded() {
        var h = HistoryStore()
        h.record(" secret", scope: "a")
        XCTAssertTrue(h.entries(scope: "a").isEmpty)
    }

    func testBlankNotRecorded() {
        var h = HistoryStore()
        h.record("   \n", scope: "a")
        h.record("", scope: "a")
        XCTAssertTrue(h.entries(scope: "a").isEmpty)
    }

    func testCapDropsOldest() {
        var h = HistoryStore()
        for i in 0...HistoryStore.cap {
            h.record("cmd\(i)", scope: "a", now: Date(timeIntervalSince1970: Double(i)))
        }
        let e = h.entries(scope: "a")
        XCTAssertEqual(e.count, HistoryStore.cap)
        XCTAssertFalse(e.contains { $0.command == "cmd0" })
        XCTAssertEqual(e.first?.command, "cmd\(HistoryStore.cap)")
    }

    func testScopesIndependent() {
        var h = HistoryStore()
        h.record("ls", scope: "a")
        h.record("pwd", scope: "b")
        XCTAssertEqual(h.entries(scope: "a").map(\.command), ["ls"])
        XCTAssertEqual(h.entries(scope: "b").map(\.command), ["pwd"])
        h.remove("ls", scope: "a")
        XCTAssertTrue(h.entries(scope: "a").isEmpty)
    }

    func testSealRoundTrip() throws {
        var h = HistoryStore()
        h.record("ls", scope: "a", now: Date(timeIntervalSince1970: 5))
        let key = SymmetricKey(size: .bits256)
        XCTAssertEqual(try HistoryStore.open(h.seal(key: key), key: key), h)
    }

    func testWrongKeyThrows() throws {
        var h = HistoryStore()
        h.record("ls", scope: "a")
        let data = try h.seal(key: SymmetricKey(size: .bits256))
        XCTAssertThrowsError(try HistoryStore.open(data, key: SymmetricKey(size: .bits256))) {
            XCTAssertEqual($0 as? VaultError, .corrupt)
        }
    }

    func testGarbageThrows() {
        XCTAssertThrowsError(try HistoryStore.open(Data([1, 2, 3]), key: SymmetricKey(size: .bits256))) {
            XCTAssertEqual($0 as? VaultError, .corrupt)
        }
    }

    func testSendableKeepsLeadingSpaceAndIsNotRecorded() {
        XCTAssertEqual(HistoryStore.sendable(" secret  \n"), " secret")
        XCTAssertNil(HistoryStore.sendable("  \n"))
        var h = HistoryStore()
        h.record(HistoryStore.sendable(" secret")!, scope: "a")
        XCTAssertTrue(h.entries(scope: "a").isEmpty)
    }

    /// AI output and pasted text can carry control/format characters; in a pty they are editing commands, and a newline
    /// would run a second line. All of them are dropped, so one Enter runs exactly the one line shown.
    func testSendableStripsControlAndFormatCharacters() {
        XCTAssertEqual(HistoryStore.sendable("ls\u{1B}[2J -la\u{07}\tx\u{202E}y\u{200B}"), "ls[2J -laxy")
        XCTAssertEqual(HistoryStore.sendable("echo a\r\nrm b\n"), "echo arm b")
        XCTAssertEqual(HistoryStore.sendable(" secret\u{85}\u{7F}"), " secret")
        XCTAssertNil(HistoryStore.sendable("\u{200B}\u{1B}\n "))
    }

    func testImportOldPrependsBelowRealEntries() {
        var h = HistoryStore()
        h.record("real1", scope: "a", now: Date(timeIntervalSince1970: 100))
        h.record("real2", scope: "a", now: Date(timeIntervalSince1970: 200))
        h.importOld(["old1", "old2", "old3"], scope: "a")
        XCTAssertEqual(h.entries(scope: "a").map(\.command), ["real2", "real1", "old3", "old2", "old1"])
    }

    func testImportOldDoesNotEvictRealAtCap() {
        var h = HistoryStore()
        for i in 0..<HistoryStore.cap { h.record("real\(i)", scope: "a", now: Date(timeIntervalSince1970: 1000 + Double(i))) }
        h.importOld((0..<10).map { "old\($0)" }, scope: "a")
        let e = h.entries(scope: "a")
        XCTAssertEqual(e.count, HistoryStore.cap)
        XCTAssertTrue(e.allSatisfy { $0.command.hasPrefix("real") })
        h.record("fresh", scope: "a")
        XCTAssertEqual(h.entries(scope: "a").count, HistoryStore.cap)
    }

    func testImportOldKeepsNewestWhenRoomIsLimited() {
        var h = HistoryStore()
        for i in 0..<(HistoryStore.cap - 2) { h.record("real\(i)", scope: "a") }
        h.importOld(["o1", "o2", "o3", "o4"], scope: "a")
        let e = h.entries(scope: "a")
        XCTAssertEqual(e.count, HistoryStore.cap)
        XCTAssertEqual(e.suffix(2).map(\.command), ["o4", "o3"])
        XCTAssertFalse(e.contains { $0.command == "o1" || $0.command == "o2" })
    }

    func testImportOldSkipsDuplicatesBlankAndLeadingSpace() {
        var h = HistoryStore()
        h.record("ls", scope: "a", now: Date(timeIntervalSince1970: 500))
        h.importOld(["ls", "  ", " secret", "pwd  ", "pwd"], scope: "a")
        XCTAssertEqual(h.entries(scope: "a").map(\.command), ["ls", "pwd"])
        XCTAssertEqual(h.entries(scope: "a")[0].lastUsed, Date(timeIntervalSince1970: 500))
    }

    func testImportOldRecordsDistinctIncreasingDates() {
        var h = HistoryStore()
        h.importOld(["a", "b", "c"], scope: "s")
        let d = h.entries(scope: "s").map(\.lastUsed)
        XCTAssertEqual(d, [Date(timeIntervalSince1970: 2), Date(timeIntervalSince1970: 1), Date(timeIntervalSince1970: 0)])
    }

    func testLoadKeepsFilesItCannotUse() throws {
        let dir = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appending(path: "history.sealed"), bad = url.appendingPathExtension("corrupt")
        let key = SymmetricKey(size: .bits256)
        XCTAssertEqual(try HistoryStore.load(from: url, key: key), HistoryStore())

        var h = HistoryStore()
        h.record("ls", scope: "a")
        let sealed = try h.seal(key: key)
        try sealed.write(to: url)
        XCTAssertEqual(try HistoryStore.load(from: url, key: key), h)

        // Unreadable: throws and stays put, so the caller knows not to save over it.
        try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: url.path)
        XCTAssertThrowsError(try HistoryStore.load(from: url, key: key))
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
        XCTAssertEqual(try Data(contentsOf: url), sealed)

        // Undecryptable: moved aside, not lost.
        XCTAssertEqual(try HistoryStore.load(from: url, key: SymmetricKey(size: .bits256)), HistoryStore())
        XCTAssertEqual(try Data(contentsOf: bad), sealed)
        XCTAssertFalse(FileManager.default.fileExists(atPath: url.path))
    }
}
