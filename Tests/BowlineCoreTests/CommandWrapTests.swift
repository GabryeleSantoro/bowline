import Foundation
import Testing
@testable import BowlineCore

private let n = "abc123XYZ789"

/// What the terminal shows right after the typed line is echoed.
private func echo(_ cmd: String = "echo hello") -> String { CommandWrap.wrapped(cmd, nonce: n) + "\n" }

@Test func wrapsSingleLine() {
    let w = CommandWrap.wrapped("ls -la", nonce: n)
    #expect(!w.contains("\n"))
    #expect(w.contains("ls -la"))
    #expect(w.contains("__BWL_S_\(n)__"))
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
