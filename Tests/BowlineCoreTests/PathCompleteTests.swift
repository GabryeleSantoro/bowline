import XCTest
@testable import BowlineCore

final class PathCompleteTests: XCTestCase {
    func testLastTokenNeedsSlashOrTilde() {
        let s = "ls /etc/ho"
        let t = PathComplete.lastToken(of: s)
        XCTAssertEqual(t?.token, "/etc/ho")
        XCTAssertEqual(t.map { String(s[$0.range]) }, "/etc/ho")
        XCTAssertEqual(PathComplete.lastToken(of: "cd ~")?.token, "~")
        XCTAssertNil(PathComplete.lastToken(of: "git status"))
        XCTAssertNil(PathComplete.lastToken(of: "ls /etc/ "))
        XCTAssertNil(PathComplete.lastToken(of: ""))
    }

    func testSplit() {
        XCTAssertTrue(PathComplete.split("/etc/ho") == ("/etc/", "ho"))
        XCTAssertTrue(PathComplete.split("~/") == ("~/", ""))
        XCTAssertTrue(PathComplete.split("a/b/c/") == ("a/b/c/", ""))
        XCTAssertTrue(PathComplete.split("/x") == ("/", "x"))
    }

    func testShellQuoteEscapesSingleQuote() {
        XCTAssertEqual(PathComplete.shellQuote("it's"), "'it'\\''s'")
        XCTAssertEqual(PathComplete.shellQuote("a b"), "'a b'")
    }

    func testShellQuoteNeutralisesSubstitution() {
        XCTAssertEqual(PathComplete.shellQuote("$(rm -rf /)"), "'$(rm -rf /)'")
        XCTAssertEqual(PathComplete.shellQuote("`id`;x"), "'`id`;x'")
    }

    func testParseFiltersPrefixKeepsSlash() {
        XCTAssertEqual(PathComplete.parse(lsOutput: "hosts\nhostname\nhttp/\npasswd\n", prefix: "ho"), ["hosts", "hostname"])
        XCTAssertEqual(PathComplete.parse(lsOutput: "http/\nhosts\n", prefix: "h"), ["http/", "hosts"])
    }

    func testEscapeForLine() {
        XCTAssertEqual(PathComplete.escapeForLine("a b'$(x)"), "a\\ b\\'\\$\\(x\\)")
        XCTAssertEqual(PathComplete.escapeForLine("dir/file-1.txt"), "dir/file-1.txt")
    }

    func testParseIgnoresBlankLines() {
        XCTAssertEqual(PathComplete.parse(lsOutput: "\na\n\n  \nb\n", prefix: ""), ["a", "b"])
    }
}
