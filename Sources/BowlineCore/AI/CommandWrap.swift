import Foundation

/// Wraps an agent command in nonce-tagged markers and reads its output/exit code back
/// out of the terminal buffer text.
public enum CommandWrap {
    public struct Extracted: Equatable, Sendable {
        public var output: String
        public var exitCode: Int32
        public var truncated: Bool
    }

    public static func nonce() -> String {
        let chars = Array("abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789")
        return String((0..<12).map { _ in chars.randomElement()! })
    }

    /// One line, so it is safe to type into bash/zsh/sh alike (not fish, which rejects `$?`). The command goes through
    /// `eval` in single quotes so `#`, `&`, `;` and unbalanced quotes can't swallow or break the end marker;
    /// eval runs in the current shell, so cd/env persist and `$?` is the command's status.
    /// The start marker first erases the screen below the cursor (ESC[J): output printed over older rows would
    /// otherwise pick up their tails.
    public static func wrapped(_ command: String, nonce: String) -> String {
        let quoted = command.replacingOccurrences(of: "'", with: "'\\''")
        return "printf '\\033[J__BWL_S_\(nonce)__\\n'; eval '\(quoted)'; printf '__BWL_E_\(nonce)_%d__\\n' $?"
    }

    public static func extract(from buffer: String, nonce: String, maxBytes: Int = 8192) -> Extracted? {
        let text = buffer.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "")
        // Only the printed marker ends in a newline: the echoed typed line has a literal `\n` after its copy.
        // Everything before the last match, and so everything in the pane before the command, is left out.
        guard let start = text.range(of: "__BWL_S_\(nonce)__\n", options: .backwards) else { return nil }
        let body = text[start.upperBound...]
        guard let end = end(in: body, nonce: nonce) else { return nil }
        var out = String(body[..<end.at])
        if out.hasSuffix("\n") { out.removeLast() }
        var truncated = false
        if out.utf8.count > maxBytes {
            var tail = Data(out.utf8.suffix(maxBytes))
            while let b = tail.first, b & 0xC0 == 0x80 { tail.removeFirst() }  // don't start mid-character
            out = String(decoding: tail, as: UTF8.self)
            truncated = true
        }
        return Extracted(output: out, exitCode: end.code, truncated: truncated)
    }

    /// The exit code in the run's end marker wherever it is, start marker or not: tells that the command is over
    /// when its output can't be read.
    public static func exitCode(in buffer: String, nonce: String) -> Int32? {
        end(in: Substring(buffer), nonce: nonce)?.code
    }

    /// End marker needs digits: the typed line has `%d`, which never matches.
    private static func end(in body: Substring, nonce: String) -> (at: Substring.Index, code: Int32)? {
        let prefix = "__BWL_E_\(nonce)_"
        var from = body.startIndex
        while let hit = body.range(of: prefix, range: from..<body.endIndex) {
            let rest = body[hit.upperBound...]
            let digits = rest.prefix { $0.isASCII && $0.isNumber }
            if !digits.isEmpty, rest.dropFirst(digits.count).hasPrefix("__"), let code = Int32(digits) {
                return (hit.lowerBound, code)
            }
            from = hit.upperBound
        }
        return nil
    }
}
