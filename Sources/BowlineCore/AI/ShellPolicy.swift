import Foundation

public enum CommandVerdict: Equatable, Sendable { case readOnly, needsApproval, rejected(String) }

public enum Gate: Equatable, Sendable { case run, ask }

extension AIMode {
    /// `.rejected` never auto-runs: it gates to `.ask`. Callers (Tasks 5-7) must still refuse `.rejected` text
    /// themselves and send it back to the model, never type it, approved or not.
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
/// Read-only is not enough: the output goes to the model provider. Programs that print file contents, process arguments
/// or environments ask too, except for `publicFiles`. No list of secret paths: `cat config` can be one, depending on
/// the directory, and `grep -r` or a symlink never names it.
/// Out of reach for a string check: the user's shell config. Aliases (including zsh global aliases, which expand in
/// argument positions), functions, a hijacked PATH, or bash `set -k` (turns `ls LD_PRELOAD=x` into an env var).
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

    /// Read-only find primaries, operators and leading options (GNU and BSD). Anything else starting with `-` asks:
    /// find variants keep adding writers (NetBSD `-rm`, BSD `-cpio`/`-ncpio`).
    static let findWords: Set<String> = [
        "-H", "-L", "-P", "-E", "-X", "-x", "-s",
        "-name", "-iname", "-path", "-ipath", "-wholename", "-iwholename", "-regex", "-iregex", "-regextype",
        "-lname", "-ilname", "-type", "-xtype", "-size", "-empty", "-links", "-inum", "-samefile", "-perm",
        "-user", "-group", "-uid", "-gid", "-nouser", "-nogroup", "-fstype", "-readable", "-writable",
        "-mtime", "-mmin", "-atime", "-amin", "-ctime", "-cmin", "-newer", "-anewer", "-cnewer", "-newermt", "-daystart",
        "-maxdepth", "-mindepth", "-depth", "-d", "-xdev", "-mount", "-follow", "-noleaf",
        "-print", "-print0", "-printf", "-ls", "-prune", "-quit", "-true", "-false",
        "-o", "-or", "-a", "-and", "-not",
    ]

    /// The only files whose contents may be read unasked, by exact path: facts about the system, never secrets.
    /// No directories, and no logs: those hold tokens too.
    static let publicFiles: Set<String> = [
        "/etc/os-release", "/usr/lib/os-release", "/etc/lsb-release", "/etc/debian_version", "/etc/redhat-release",
        "/etc/alpine-release", "/etc/hostname", "/etc/timezone", "/etc/shells",
        "/proc/cpuinfo", "/proc/meminfo", "/proc/loadavg", "/proc/uptime", "/proc/version",
    ]

    static func allPublic(_ files: ArraySlice<String>) -> Bool {
        !files.isEmpty && files.allSatisfy(publicFiles.contains)
    }

    /// `ps -o` columns without arguments or environment.
    static let psColumns: Set<String> = ["pid", "ppid", "pgid", "user", "uid", "comm", "stat", "state", "pcpu", "pmem",
                                         "%cpu", "%mem", "rss", "vsz", "etime", "time", "start", "lstart", "tty", "nice"]

    /// Allowlisted programs that can still write, or print what must not leave the machine, given the wrong arguments.
    static func argsReadOnly(_ program: String, _ args: ArraySlice<String>) -> Bool {
        switch program {
        case "cat": return allPublic(args)
        // Options come first: `-5`, or `-n 5` / `-c 5`. Anything after them is a file.
        case "head", "tail":
            var files = args
            if let option = files.first, option.hasPrefix("-") {
                files = files.dropFirst()
                if option == "-n" || option == "-c" {
                    guard let count = files.popFirst(), count.wholeMatch(of: /[0-9]+/) != nil else { return false }
                } else if option.wholeMatch(of: /-[nc]?[0-9]+/) == nil {
                    return false
                }
            }
            return allPublic(files)
        // Simple flags, the pattern, then files. No `-r`, and no `-f`, which reads a file.
        case "grep":
            let operands = args.drop { $0.wholeMatch(of: /-[incvEFwx]+/) != nil }
            guard let pattern = operands.first, !pattern.hasPrefix("-") else { return false }
            return allPublic(operands.dropFirst())
        // Plain `ps` shows arguments on BSD and macOS, so the columns must be named.
        case "ps":
            let rest = args.first == "-A" ? args.dropFirst() : args
            guard rest.count == 2, rest.first == "-o", let columns = rest.last else { return false }
            return columns.split(separator: ",", omittingEmptySubsequences: false).allSatisfy { psColumns.contains(String($0)) }
        // `--files0-from=F` (or an abbreviation) prints F's lines in its errors.
        case "du", "wc": return !args.contains { $0.hasPrefix("--f") }
        // Actions that run, delete or write stay blocked by prefix (-execdir, -okdir, -fprint0, -fprintf), even if
        // one is ever added to findWords. Other `-` words must be known, or a value like `-7`, `-10k` (-mtime, -size).
        case "find": return args.allSatisfy { a in
            !["-exec", "-ok", "-delete", "-fprint", "-fls"].contains { a.hasPrefix($0) }
                && (!a.hasPrefix("-") || findWords.contains(a) || a.wholeMatch(of: /-[0-9]+[cwbkMGTPsmhd]?/) != nil)
        }
        // `date 0101…`, `-s` and `--set` (or a getopt abbreviation like `--s`) set the clock, and busybox sets it
        // from a second operand (`date +%s +30`): `-u` and at most one `+FORMAT`.
        case "date": return args.allSatisfy { $0 == "-u" || $0.hasPrefix("+") } && args.count { $0.hasPrefix("+") } <= 1
        // illumos/Solaris `uname -S name` sets the nodename: display flags only, alone or combined (`-sr`).
        case "uname": return args.allSatisfy { $0.count > 1 && $0.hasPrefix("-") && $0.dropFirst().allSatisfy("asnrvmpoi".contains) }
        // `hostname name`, `-F file` and `-b name` set the hostname; only display flags pass.
        case "hostname": return args.allSatisfy { ["-a", "-A", "-d", "-f", "-i", "-I", "-s"].contains($0) }
        // `-C` writes magic.mgc, `-f F` and `-m F` print F's lines in their errors: only display flags pass.
        case "file": return args.allSatisfy { !$0.hasPrefix("-") || ["-b", "-i", "-I", "-L", "-h"].contains($0) }
        default: return true
        }
    }
}
