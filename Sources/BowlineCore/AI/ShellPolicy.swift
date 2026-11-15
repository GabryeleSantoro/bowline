import Foundation

public enum CommandVerdict: Equatable, Sendable { case readOnly, needsApproval, rejected(String) }

public enum Gate: Equatable, Sendable { case run, ask }

extension AIMode {
    /// The caller sends `.rejected` back to the model before gating; should one reach the gate anyway, it never runs.
    public func gate(for verdict: CommandVerdict) -> Gate {
        switch (self, verdict) {
        case (_, .rejected), (.ask, _), (.safe, .needsApproval): .ask
        case (.safe, .readOnly), (.full, _): .run
        }
    }
}

/// Decides whether an AI command may run unasked in Safe mode. An allowlist that fails closed: anything it does not
/// fully understand is `.needsApproval`. The command is typed into an interactive shell of unknown flavour
/// (bash/zsh/sh/fish), so every check works on Unicode scalars, never on `Character`s (`"\r\n"` is one Character,
/// and `>` + U+0301 is not `">"`).
public enum ShellPolicy {
    static let programs: Set<String> = ["ls", "cat", "head", "tail", "wc", "df", "du", "ps", "uptime", "whoami", "id",
                                        "hostname", "uname", "pwd", "echo", "date", "stat", "file", "grep", "find"]

    /// A read-only command uses only these. Everything else asks, notably `; & | < > ( ) { } [ ] * ? ! # ^ $ \` and
    /// backtick: operators, redirection, substitution, zsh glob qualifiers (`*(e:…:)` runs code), globs and braces
    /// (a file named `-delete` turns `find . *` into a delete; `{-delete,x}` expands to one), history expansion
    /// (`!!` re-injects an old line) and escapes. `$` asks even alone: `echo $HOME` is harmless, but a variable's
    /// value is invisible here (`find . $X`) and `$[…]` arithmetic can run code. Non-ASCII asks too.
    static let safe = Set(("abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789" + " -_./,:=+%@~'\"").unicodeScalars)

    public static func classify(_ command: String) -> CommandVerdict {
        if command.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return .rejected("empty command") }
        // Typed into a live shell these are keystrokes or invisible text in every mode: \r or Ctrl-O submits the line
        // early, a tab triggers completion (`find . -dele<Tab>` can become `-delete`), and an approval card can't show them.
        let invisible = command.unicodeScalars.contains {
            switch $0.properties.generalCategory {
            case .control, .format, .lineSeparator, .paragraphSeparator: true
            default: false
            }
        }
        if invisible { return .rejected("commands must be one line of plain text: no newlines, tabs or control characters (use spaces)") }

        guard command.unicodeScalars.allSatisfy(safe.contains), let words = words(command), let first = words.first
        else { return .needsApproval }
        // A path is the allowlisted program only in a root-owned system dir: `./ls` or `/tmp/ls` could be anything.
        let name = ["/bin/", "/usr/bin/"].first { first.hasPrefix($0) }.map { String(first.dropFirst($0.count)) } ?? first
        guard programs.contains(name) else { return .needsApproval }
        return argsReadOnly(name, words.dropFirst()) ? .readOnly : .needsApproval
    }

    /// Splits on spaces and removes quotes as the shell will, so `find . -del''ete` is seen as `-delete`. Only safe
    /// scalars reach here, so quotes have no other effect. Nil when a quote is left open (the shell would wait for more).
    static func words(_ command: String) -> [String]? {
        var words: [String] = [], word: String?, quote: Unicode.Scalar?
        for s in command.unicodeScalars {
            if s == quote {
                quote = nil
            } else if quote == nil, s == "'" || s == "\"" {
                quote = s
                word = word ?? ""   // `''` is an empty word, not nothing
            } else if quote == nil, s == " " {
                if let w = word { words.append(w) }
                word = nil
            } else {
                word = (word ?? "") + String(s)
            }
        }
        if quote != nil { return nil }
        if let word { words.append(word) }
        return words
    }

    /// Allowlisted programs that can still write, given the wrong arguments.
    static func argsReadOnly(_ program: String, _ args: ArraySlice<String>) -> Bool {
        switch program {
        // Actions that run, delete or write. Prefixes also cover -execdir, -okdir, -fprint0 and -fprintf.
        case "find": !args.contains { a in ["-exec", "-ok", "-delete", "-fprint", "-fls"].contains { a.hasPrefix($0) } }
        // `date 0101…`, `-s` and `--set` (or a getopt abbreviation like `--s`) set the clock.
        case "date": args.allSatisfy { $0 == "-u" || $0.hasPrefix("+") }
        // `hostname name`, `-F file` and `-b name` set the hostname; only display flags pass.
        case "hostname": args.allSatisfy { ["-a", "-A", "-d", "-f", "-i", "-I", "-s"].contains($0) }
        // `-C` / `--compile` writes magic.mgc; getopt_long takes abbreviations, so any `--c…` asks.
        case "file": !args.contains { $0.hasPrefix("--c") || ($0.hasPrefix("-") && !$0.hasPrefix("--") && $0.contains("C")) }
        default: true
        }
    }
}
