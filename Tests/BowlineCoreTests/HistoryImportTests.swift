import XCTest
@testable import BowlineCore

final class HistoryImportTests: XCTestCase {
    private func d(_ s: String) -> Data { Data(s.utf8) }

    func testZshExtendedFormat() {
        XCTAssertEqual(HistoryImport.zsh(d(": 1700000000:0;ls -la\n")), ["ls -la"])
    }

    func testZshPlainLines() {
        XCTAssertEqual(HistoryImport.zsh(d("ls\npwd\n")), ["ls", "pwd"])
    }

    func testZshContinuedLines() {
        XCTAssertEqual(HistoryImport.zsh(d("echo a \\\nb\n")), ["echo a \nb"])
    }

    func testBashSkipsTimestampComments() {
        XCTAssertEqual(HistoryImport.bash(d("#1700000000\nls\n#1700000001\npwd\n")), ["ls", "pwd"])
    }

    func testInvalidUTF8DoesNotDropNeighbours() {
        var data = d("first\nbad")
        data.append(0xFF)
        data.append(d("x\nlast\n"))
        let out = HistoryImport.zsh(data)
        XCTAssertEqual(out.count, 3)
        XCTAssertEqual(out.first, "first")
        XCTAssertEqual(out.last, "last")
        XCTAssertEqual(HistoryImport.bash(data).count, 3)
    }

    func testBlankLinesSkipped() {
        XCTAssertEqual(HistoryImport.zsh(d("\nls\n  \n\npwd\n")), ["ls", "pwd"])
        XCTAssertEqual(HistoryImport.bash(d("\nls\n\n")), ["ls"])
    }
}
