import Foundation

/// Pure helpers for completing a path in the command bar. Listing the directory is the app's job.
public enum PathComplete {
    /// The last space-separated word, if it looks like a path (has a `/` or starts with `~`).
    /// ponytail: a path with spaces in it is not recognised; backslash/quote-aware splitting if it matters.
    public static func lastToken(of input: String) -> (token: String, range: Range<String.Index>)? {
        guard let start = input.lastIndex(of: " ").map({ input.index(after: $0) }) ?? (input.isEmpty ? nil : input.startIndex),
              start < input.endIndex else { return nil }
        let token = String(input[start...])
        guard token.contains("/") || token.hasPrefix("~") else { return nil }
        return (token, start..<input.endIndex)
    }

    /// `"/etc/ho"` -> `("/etc/", "ho")`. No slash: the whole token is the prefix.
    public static func split(_ token: String) -> (dir: String, prefix: String) {
        guard let slash = token.lastIndex(of: "/") else { return ("", token) }
        return (String(token[...slash]), String(token[token.index(after: slash)...]))
    }

    /// Always quotes, so the text is one inert word to a POSIX shell (`$`, backticks, `;` and spaces included).
    public static func shellQuote(_ s: String) -> String {
        "'" + s.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }

    /// A completed name as it is put back on the bar line: unsafe characters get a backslash, so accepting a
    /// suggestion and pressing Enter can never run `$(...)`, backticks or `;` hidden in a file name.
    public static func escapeForLine(_ s: String) -> String {
        let safe = Set("ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789_./@%+=:,-~")
        return String(s.flatMap { safe.contains($0) ? [$0] : ["\\", $0] })
    }

    /// Lines of `ls -1p` (directories end in `/`) that start with `prefix`, blanks dropped.
    public static func parse(lsOutput: String, prefix: String) -> [String] {
        lsOutput.split(whereSeparator: \.isNewline)
            .map(String.init)
            .filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty && $0.hasPrefix(prefix) }
    }
}
