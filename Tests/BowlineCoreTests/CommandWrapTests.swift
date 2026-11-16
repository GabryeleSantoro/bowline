import Foundation
import SwiftTerm
import Testing
@testable import BowlineCore

private let n = "abc123XYZ789"

/// What the terminal shows right after the typed line is echoed.
private func echo(_ cmd: String = "echo hello") -> String { CommandWrap.wrapped(cmd, nonce: n) + "\n" }

@Test func wrapsSingleLine() {
    let w = CommandWrap.wrapped("ls -la", nonce: n)
    #expect(!w.contains("\n"))
    #expect(w.contains("ls -la"))
    #expect(w.hasPrefix("printf '\\033[J__BWL_S_\(n)__\\n'; "))  // erases below the cursor first
    #expect(w.contains("__BWL_E_\(n)_%d__"))
}

@Test func nonceIsTwelveAlphanumerics() {
    let a = CommandWrap.nonce()
    #expect(a.count == 12 && a.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber) })
    #expect(a != CommandWrap.nonce())
}

@Test func extractsOutputAndExit() {
    let buf = "$ " + echo() + "__BWL_S_\(n)__\nhello\n__BWL_E_\(n)_0__\n$ "
    #expect(CommandWrap.extract(from: buf, nonce: n) == .init(output: "hello", exitCode: 0, truncated: false))
}

@Test func returnsNilBeforeEndMarker() {
    #expect(CommandWrap.extract(from: "$ " + echo() + "__BWL_S_\(n)__\npartial\n", nonce: n) == nil)
}

@Test func typedEchoDoesNotEndCommand() {
    #expect(CommandWrap.extract(from: "$ " + echo(), nonce: n) == nil)
}

@Test func ignoresOtherNonce() {
    let buf = echo() + "__BWL_S_\(n)__\nhi\n__BWL_E_otherNONCE12_0__\n"
    #expect(CommandWrap.extract(from: buf, nonce: n) == nil)
}

@Test func nonZeroExit() {
    let buf = echo("nope") + "__BWL_S_\(n)__\nsh: nope: not found\n__BWL_E_\(n)_127__\n"
    #expect(CommandWrap.extract(from: buf, nonce: n)?.exitCode == 127)
}

@Test func logContainingMarkerTextOfOtherRunDoesNotConfuse() {
    let log = "__BWL_S_zzzzzzzzzzzz__\nold\n__BWL_E_zzzzzzzzzzzz_9__\n"
    let buf = "__BWL_S_\(n)__\nstale run\n__BWL_E_\(n)_1__\n" + echo("cat log")
        + "__BWL_S_\(n)__\n" + log + "__BWL_E_\(n)_0__\n"
    let r = CommandWrap.extract(from: buf, nonce: n)
    #expect(r?.output == "__BWL_S_zzzzzzzzzzzz__\nold\n__BWL_E_zzzzzzzzzzzz_9__")
    #expect(r?.exitCode == 0)
}

@Test func handlesCRLFBuffers() {
    let buf = ("$ " + echo() + "__BWL_S_\(n)__\nline1\nline2\n__BWL_E_\(n)_3__\n$   \n\n")
        .replacingOccurrences(of: "\n", with: "\r\n")
    #expect(CommandWrap.extract(from: buf, nonce: n) == .init(output: "line1\nline2", exitCode: 3, truncated: false))
}

@Test func outputWithoutTrailingNewlineStillEnds() {
    let buf = echo("printf hi") + "__BWL_S_\(n)__\nhi__BWL_E_\(n)_0__\n"
    #expect(CommandWrap.extract(from: buf, nonce: n)?.output == "hi")
}

@Test func truncatesToLastBytes() {
    let body = String(repeating: "a", count: 5_000) + String(repeating: "b", count: 5_000 - 4) + "TAIL"
    let buf = echo() + "__BWL_S_\(n)__\n\(body)\n__BWL_E_\(n)_0__\n"
    let r = CommandWrap.extract(from: buf, nonce: n)
    #expect(r?.truncated == true)
    #expect(r?.output.utf8.count == 8192)
    #expect(r?.output.hasSuffix("bTAIL") == true)
}

@Test func wrapsCommandWithSingleQuotesAsOneLine() {
    let w = CommandWrap.wrapped("echo 'a' \"b\"", nonce: n)
    #expect(!w.contains("\n"))
    #expect(w.contains("eval 'echo '\\''a'\\'' \"b\"'"))
}

@Test func truncationNeverSplitsMultibyteCharacter() {
    let body = "a" + String(repeating: "é", count: 5_000) + "🙂"  // cut lands inside an é
    let buf = echo() + "__BWL_S_\(n)__\n\(body)\n__BWL_E_\(n)_0__\n"
    let r = CommandWrap.extract(from: buf, nonce: n)
    #expect(r?.truncated == true)
    #expect(r?.output.contains("\u{FFFD}") == false)
    #expect(r?.output.hasPrefix("é") == true)
    #expect(r?.output.hasSuffix("é🙂") == true)
}

@Test func exitCodeNeedsNoStartMarker() {
    // Text left at the prompt glued onto the typed line: the start marker never printed on its own line.
    let buf = "SECRET old screen\n$ ls -la" + echo() + "ls: __BWL_S_\(n)__\\n: No such file\nhello\n__BWL_E_\(n)_0__\n$ "
    #expect(CommandWrap.extract(from: buf, nonce: n) == nil)
    #expect(CommandWrap.exitCode(in: buf, nonce: n) == 0)
    #expect(CommandWrap.exitCode(in: "$ " + echo(), nonce: n) == nil)  // the typed line's `%d` never matches
    #expect(CommandWrap.exitCode(in: "__BWL_E_otherNONCE12_3__", nonce: n) == nil)
}

@Test func keepsTrailingSpacesInOutputLinesWithCRLF() {
    let buf = (echo() + "__BWL_S_\(n)__\nkeep  \nx\n__BWL_E_\(n)_0__\n").replacingOccurrences(of: "\n", with: "\r\n")
    #expect(CommandWrap.extract(from: buf, nonce: n)?.output == "keep  \nx")
}

// MARK: Executed through real shells (no typed-line echo here)

private func output(_ shell: String, _ command: String) throws -> String {
    let p = Process()
    p.executableURL = URL(fileURLWithPath: shell)
    p.arguments = ["-c", CommandWrap.wrapped(command, nonce: n)]
    let pipe = Pipe()
    p.standardOutput = pipe
    p.standardError = pipe
    try p.run()
    let data = pipe.fileHandleForReading.readDataToEndOfFile()
    p.waitUntilExit()
    return String(decoding: data, as: UTF8.self)
}

private func run(_ shell: String, _ command: String) throws -> CommandWrap.Extracted? {
    CommandWrap.extract(from: try output(shell, command), nonce: n)
}

private let shells = ["/bin/sh", "/bin/bash", "/bin/zsh"].filter { FileManager.default.isExecutableFile(atPath: $0) }

private final class Quiet: TerminalDelegate {
    func send(source: Terminal, data: ArraySlice<UInt8>) {}
}

/// The prompt sits above older text (a partly cleared screen): output printed over those rows would read back with
/// their tails ("hiCRET-3") unless the start marker erases below the cursor first.
@Test(arguments: shells)
func startMarkerErasesOlderRowsBelow(shell: String) throws {
    let raw = try output(shell, "echo hi")
    #expect(raw.hasPrefix("\u{1B}[J__BWL_S_\(n)__\n"))  // this shell's printf turns `\033` into ESC

    func screen(_ shellOutput: String) -> String {
        let quiet = Quiet()
        let term = Terminal(delegate: quiet, options: TerminalOptions(cols: 120, rows: 12))
        term.feed(text: (0..<10).map { "SECRET-\($0)" }.joined(separator: "\r\n"))
        term.feed(text: "\u{1B}[2;1H$ " + echo("echo hi").replacingOccurrences(of: "\n", with: "\r\n"))
        term.feed(text: shellOutput.replacingOccurrences(of: "\n", with: "\r\n"))  // the tty's onlcr
        return (0..<12).compactMap { term.getLine(row: $0)?.translateToString(trimRight: true) }.joined(separator: "\n")
    }
    #expect(CommandWrap.extract(from: screen(raw), nonce: n)?.output == "hi")
    // Without the erase the test would catch the leak.
    let unerased = raw.replacingOccurrences(of: "\u{1B}[J", with: "")
    #expect(CommandWrap.extract(from: screen(unerased), nonce: n)?.output == "hiCRET-3")
}

@Test(arguments: shells, [
    ("echo hi # note", "hi", 0),
    ("sleep 0.1 &", "", 0),
    ("true;", "", 0),
    ("echo \"it's\"", "it's", 0),
    ("echo 'a' 'b'", "a b", 0),
    ("false", "", 1),
    ("echo $((1+1))", "2", 0),
] as [(String, String, Int32)])
func executedWrappedLine(shell: String, case c: (String, String, Int32)) throws {
    let r = try run(shell, c.0)
    #expect(r == .init(output: c.1, exitCode: c.2, truncated: false))
}

@Test(arguments: shells)
func unbalancedQuoteStillReachesEndMarker(shell: String) throws {
    let r = try run(shell, "echo \"oops")
    #expect(r != nil)
    #expect(r?.exitCode != 0)
}

@Test(arguments: shells)
func trailingBackslashStillReachesEndMarker(shell: String) throws {
    #expect(try run(shell, "echo hi \\") != nil)
}
