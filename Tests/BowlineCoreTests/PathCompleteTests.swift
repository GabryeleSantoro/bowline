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

    func testParseDropsControlAndFormatCharacters() {
        let out = "ok\n\u{1B}[31mred\nbell\u{07}\nc1\u{85}x\nrtl\u{202E}gpj\nfine-name\n"
        XCTAssertEqual(PathComplete.parse(lsOutput: out, prefix: ""), ["ok", "fine-name"])
        XCTAssertEqual(PathComplete.parse(lsOutput: "a\tb\nab\n", prefix: "a"), ["ab"])
    }

    func testLsArgumentsCannotConnectDirectly() throws {
        let a = try XCTUnwrap(PathComplete.lsArguments(configPath: "/c.conf", alias: "h", controlPath: "/cm/x", dir: "~/it's"))
        XCTAssertTrue(a.contains("ProxyCommand=/usr/bin/false"))
        XCTAssertTrue(a.contains("ControlPath=/cm/x"))
        XCTAssertTrue(a.contains("BatchMode=yes"))
        XCTAssertEqual(a.last, "ls -1p -- ~/'it'\\''s'")
        XCTAssertEqual(try XCTUnwrap(PathComplete.lsArguments(configPath: "c", alias: "h", controlPath: "x", dir: "/a b/")).last,
                       "ls -1p -- '/a b/'")
    }

    func testLsArgumentsRejectsBackslashAndRelative() {
        XCTAssertNil(PathComplete.lsArguments(configPath: "c", alias: "h", controlPath: "x", dir: "/a\\ b/"))
        XCTAssertNil(PathComplete.lsArguments(configPath: "c", alias: "h", controlPath: "x", dir: "rel/"))
        XCTAssertFalse(PathComplete.isProbeSafe(dir: "/a\\"))
        XCTAssertTrue(PathComplete.isProbeSafe(dir: "/a/"))
    }

    /// Under a C/POSIX remote locale readline's convert-meta turns high-bit bytes into editing commands (U+0145 is
    /// C5 85: M-E, then M-C-e = shell-expand-line, which strips the backslash escapes). Remote names: printable ASCII only.
    func testParseRemoteKeepsOnlyPrintableASCII() {
        let out = "$(touch${IFS}PWNED)\u{0145}x\n\u{0145}\ncafé/\nplain\n$(touch x)\n"
        XCTAssertEqual(PathComplete.parse(lsOutput: out, prefix: ""), ["plain", "$(touch x)"])
        XCTAssertEqual(PathComplete.parse(lsOutput: out, prefix: "", asciiOnly: true), ["plain", "$(touch x)"])
        XCTAssertEqual(PathComplete.parse(lsOutput: out, prefix: "", asciiOnly: false),
                       ["$(touch${IFS}PWNED)\u{0145}x", "\u{0145}", "café/", "plain", "$(touch x)"])
        XCTAssertEqual(PathComplete.parse(lsOutput: "c\u{1B}x\n", prefix: "", asciiOnly: false), [])
    }

    func testParseIgnoresBlankLines() {
        XCTAssertEqual(PathComplete.parse(lsOutput: "\na\n\n  \nb\n", prefix: ""), ["a", "b"])
    }
}
