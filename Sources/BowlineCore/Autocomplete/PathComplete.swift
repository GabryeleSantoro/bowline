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
    /// suggestion and pressing Enter can never run `$(...)`, backticks or `;` hidden in a file name. For remote names
    /// this relies on `parse(asciiOnly:)` having dropped anything outside printable ASCII.
    public static func escapeForLine(_ s: String) -> String {
        let safe = Set("ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789_./@%+=:,-~")
        return String(s.flatMap { safe.contains($0) ? [$0] : ["\\", $0] })
    }

    /// Lines of `ls -1p` (directories end in `/`) that start with `prefix`. Blanks are dropped, and so is any name
    /// with a control (Cc, incl. ESC and C1) or format (Cf, e.g. bidi override) character: remote names are untrusted
    /// and the line is typed into a pty, where such bytes are editing commands, not text.
    /// `asciiOnly` (every remote listing) also drops any name outside printable ASCII: under a C/POSIX remote locale
    /// readline's convert-meta reads high-bit bytes as Meta keys, so U+0145 (C5 85) becomes M-E, M-C-e
    /// (shell-expand-line), which strips the backslash escapes before Enter runs the line.
    public static func parse(lsOutput: String, prefix: String, asciiOnly: Bool = true) -> [String] {
        lsOutput.split(separator: "\n") // not isNewline: U+0085 etc. would split one hostile name into two clean ones
            .map(String.init)
            .filter { name in
                !name.trimmingCharacters(in: .whitespaces).isEmpty && name.hasPrefix(prefix)
                    && !name.unicodeScalars.contains { [.control, .format].contains($0.properties.generalCategory) }
                    && (!asciiOnly || name.unicodeScalars.allSatisfy { (0x20...0x7E).contains($0.value) })
            }
    }

    /// Fail closed for non-POSIX remote shells (fish honours `\` inside single quotes). Escaped dirs never complete.
    public static func isProbeSafe(dir: String) -> Bool { !dir.contains("\\") }

    /// ssh arguments for the remote `ls`, or nil if `dir` must not be probed. Pinning `ControlPath` to the master's
    /// resolved path and forcing `ProxyCommand=/usr/bin/false` means ssh can use the mux socket but, if it is gone,
    /// cannot fall back to a direct (or jump-host) login. Only `~/` is left unquoted; `--` precedes the path.
    public static func lsArguments(configPath: String, alias: String, controlPath: String, dir: String) -> [String]? {
        guard isProbeSafe(dir: dir), dir.hasPrefix("/") || dir.hasPrefix("~/") else { return nil }
        let arg = dir.hasPrefix("~/") ? "~/" + shellQuote(String(dir.dropFirst(2))) : shellQuote(dir)
        return ["-F", configPath, "-o", "ControlPath=" + controlPath, "-o", "ProxyCommand=/usr/bin/false",
                "-o", "BatchMode=yes", "-o", "ControlMaster=no", "-o", "ClearAllForwardings=yes",
                alias, "ls -1p -- " + arg]
    }
}
