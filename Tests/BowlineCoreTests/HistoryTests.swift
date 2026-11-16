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
}
