import CryptoKit
import Foundation
import Testing
@testable import BowlineCore

@Suite struct SessionLogTests {
    let key = SymmetricKey(size: .bits256)

    func sample() throws -> Data {
        var w = SessionLogWriter(key: key, header: .init(title: "web", cols: 80, rows: 24, started: Date(timeIntervalSince1970: 1)))
        w.appendOutput(Data("\u{1B}[31mred\u{1B}[0m".utf8))
        w.appendResize(cols: 100, rows: 30)
        w.appendOutput(Data("done".utf8))
        return w.takeNew()
    }

    @Test func roundTrip() throws {
        let r = try SessionLogReader(data: sample(), key: key)
        #expect(r.header.title == "web" && r.header.cols == 80)
        #expect(r.events == [.output(Data("\u{1B}[31mred\u{1B}[0m".utf8)), .resize(cols: 100, rows: 30), .output(Data("done".utf8))])
        #expect(!r.truncated)
    }

    @Test func truncatedTailStopsCleanly() throws {
        let d = try sample()
        let r = try SessionLogReader(data: d.dropLast(5), key: key)
        #expect(r.truncated && r.events.count == 2)
    }

    @Test func tamperedFrameThrows() throws {
        var d = try sample()
        d[d.count - 3] ^= 0xFF
        #expect(throws: SessionLogError.self) { try SessionLogReader(data: d, key: key) }
    }

    @Test func wrongKeyThrows() throws {
        #expect(throws: SessionLogError.self) { try SessionLogReader(data: sample(), key: SymmetricKey(size: .bits256)) }
    }

    @Test func notALogThrows() {
        #expect(throws: SessionLogError.self) { try SessionLogReader(data: Data("hello".utf8), key: key) }
    }

    @Test func headerOnly() throws {
        #expect(try SessionLogReader.header(of: sample(), key: key).title == "web")
    }

    @Test func bookmarksRoundTrip() throws {
        let marks = [LogBookmark(offset: 12, note: "deploy started")]
        #expect(try LogBookmark.open(LogBookmark.seal(marks, key: key), key: key) == marks)
        #expect(throws: SessionLogError.self) { try LogBookmark.open(Data("x".utf8), key: key) }
    }
}
