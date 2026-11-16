import Foundation

public struct Suggestion: Equatable, Sendable, Identifiable {
    public enum Source: Sendable { case history, snippet, option, path }
    public var id: String { "\(source)-\(text)" }
    public var text: String
    public var detail: String?
    public var source: Source

    public init(text: String, detail: String? = nil, source: Source) {
        self.text = text
        self.detail = detail
        self.source = source
    }

    /// The bar line after accepting this suggestion for `line`. Paths already hold the whole line; the rest keep its
    /// leading whitespace, since a leading space is what keeps a command out of history.
    public func accepted(on line: String) -> String {
        source == .path ? text : String(line.prefix(while: \.isWhitespace)) + text
    }
}

/// Small static table of common subcommands/flags, offered after "<cmd> ".
public enum OptionsTable {
    public static let commands: [String: [String]] = [
        "git": ["status", "commit", "push", "pull", "checkout", "branch", "log", "diff", "add", "stash"],
        "ls": ["-la", "-l", "-lh", "-a", "-R"],
        "docker": ["ps", "images", "run", "exec", "logs", "build", "compose", "stop", "rm"],
        "systemctl": ["status", "start", "stop", "restart", "enable", "disable", "daemon-reload"],
        "journalctl": ["-u", "-f", "-xe", "--since"],
        "tar": ["-xzf", "-czf", "-xvf", "-tf"],
        "grep": ["-r", "-i", "-n", "-v", "-E"],
        "ssh": ["-i", "-p", "-L", "-R", "-J"],
        "kubectl": ["get", "describe", "logs", "apply", "delete", "exec", "rollout"],
        "apt": ["update", "upgrade", "install", "remove", "search"],
        "chmod": ["+x", "-R", "755", "644"],
        "du": ["-sh", "-h"],
        "df": ["-h"],
        "ps": ["aux", "-ef"],
        "rm": ["-rf", "-r", "-i"],
    ]
}

public struct SuggestionEngine {
    /// Order: history (recent, then frequent), snippets, options. Truncated to `limit`.
    public static func suggest(
        for input: String, history: [HistoryEntry], snippets: [Snippet], limit: Int = 8
    ) -> [Suggestion] {
        guard !input.isEmpty else { return [] }
        var out: [Suggestion] = []

        let hist = history
            .filter { $0.command.hasPrefix(input) && $0.command != input }
            .sorted { ($0.lastUsed, $0.count) > ($1.lastUsed, $1.count) }
        out += hist.map { Suggestion(text: $0.command, source: .history) }

        for s in snippets
        where (s.label.localizedCaseInsensitiveContains(input) || s.text.localizedCaseInsensitiveContains(input))
            && s.text != input {
            out.append(Suggestion(text: s.text, detail: s.label, source: .snippet))
        }

        if let sp = input.firstIndex(of: " ") {
            let cmd = String(input[..<sp]), rest = String(input[input.index(after: sp)...])
            for opt in OptionsTable.commands[cmd] ?? [] where opt.hasPrefix(rest) && opt != rest {
                out.append(Suggestion(text: "\(cmd) \(opt)", source: .option))
            }
        }
        return Array(out.prefix(limit))
    }
}

/// Temporary / per-session off switch for autocomplete.
public struct AutocompleteGate: Codable, Equatable, Sendable {
    public var disabledUntil: Date?
    public var sessionOff: Bool

    public init(disabledUntil: Date? = nil, sessionOff: Bool = false) {
        self.disabledUntil = disabledUntil
        self.sessionOff = sessionOff
    }

    public func isActive(now: Date = .now) -> Bool {
        if sessionOff { return false }
        if let until = disabledUntil, until > now { return false }
        return true
    }
}
