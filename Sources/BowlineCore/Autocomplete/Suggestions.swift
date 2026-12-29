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

/// Common subcommands and flags, offered after "<command> ", most used first. The order for `git` and `ls` follows the
/// counts in Schröder & Cito's study of 2.2M shell aliases (arXiv 2012.10206); the rest is a judgement call.
/// A key may be two words (`docker compose`).
public enum OptionsTable {
    public static let commands: [String: [String]] = [
        // Files and text
        "ls": ["-la", "-l", "-lh", "-a", "-A", "-lt", "-R"],
        "cd": ["..", "-", "~"],
        "grep": ["-r", "-i", "-n", "-v", "-E", "-rn", "-l", "--color=auto"],
        "rg": ["-i", "-n", "-l", "--files", "--hidden"],
        "find": [". -name", ". -type f", ". -type d", ". -mtime -1", ". -size +100M"],
        "cat": ["-n"],
        "tail": ["-f", "-n 100", "-F"],
        "head": ["-n 20", "-c 100"],
        "less": ["-N", "-S", "+F"],
        "cp": ["-r", "-a", "-i", "-v"],
        "mv": ["-i", "-n", "-v"],
        "rm": ["-r", "-i", "-f", "-rf"],
        "mkdir": ["-p"],
        "ln": ["-s", "-sf"],
        "chmod": ["+x", "-R", "755", "644", "600"],
        "chown": ["-R"],
        "tar": ["-xzf", "-czf", "-xvf", "-tf"],
        "zip": ["-r"],
        "unzip": ["-l", "-d"],
        "rsync": ["-avz", "-avzn", "-avz --delete", "-avz --progress"],
        "sort": ["-n", "-r", "-u", "-h"],
        "wc": ["-l", "-w", "-c"],
        "sed": ["-n", "-E"],
        "awk": ["-F"],
        "xargs": ["-n 1", "-0", "-I {}"],
        "diff": ["-u", "-r"],
        "du": ["-sh", "-h", "-sh *"],
        "df": ["-h", "-i"],
        // System
        "ps": ["aux", "-ef"],
        "kill": ["-9", "-15", "-HUP", "-l"],
        "lsof": ["-i", "-i :80", "-p", "-nP -iTCP -sTCP:LISTEN"],
        "free": ["-h", "-m"],
        "uname": ["-a", "-r", "-m"],
        "crontab": ["-l", "-e"],
        "systemctl": ["status", "restart", "start", "stop", "enable --now", "disable", "daemon-reload", "list-units --failed"],
        "journalctl": ["-u", "-f", "-xe", "--since today", "-b", "-p err"],
        "dmesg": ["-T", "-w"],
        "ufw": ["status", "allow", "deny", "enable", "reload"],
        "useradd": ["-m -s /bin/bash"],
        "usermod": ["-aG"],
        "tmux": ["attach", "new -s", "ls", "kill-session -t"],
        // Network
        "ssh": ["-i", "-p", "-L", "-R", "-D", "-J", "-v"],
        "scp": ["-r", "-P", "-i"],
        "curl": ["-I", "-L", "-O", "-s", "-v", "-fsSL", "-X POST", "-o"],
        "wget": ["-c", "-O", "-q"],
        "ping": ["-c 4"],
        "dig": ["+short", "+trace", "-x"],
        "ip": ["a", "r", "link", "neigh"],
        "ss": ["-tulpn", "-tn", "-s"],
        "netstat": ["-an", "-rn", "-tulpn"],
        "nc": ["-zv", "-l"],
        // Packages
        "brew": ["install", "update", "upgrade", "list", "search", "info", "uninstall", "cleanup", "services", "doctor"],
        "brew services": ["list", "start", "stop", "restart"],
        "apt": ["update", "upgrade", "install", "remove", "search", "autoremove", "list --installed", "show"],
        "apt-get": ["update", "install", "upgrade", "remove", "dist-upgrade", "autoremove"],
        "dpkg": ["-l", "-i", "-L", "-S"],
        "dnf": ["install", "update", "search", "remove", "info", "list installed"],
        "yum": ["install", "update", "search", "remove", "info", "list installed"],
        "pacman": ["-Syu", "-S", "-Ss", "-R", "-Qi"],
        "apk": ["add", "update", "upgrade", "del", "search"],
        "snap": ["list", "install", "refresh", "remove"],
        // macOS
        "defaults": ["read", "write", "delete"],
        "launchctl": ["list", "print", "bootstrap", "bootout", "kickstart -k"],
        "diskutil": ["list", "info"],
        "softwareupdate": ["-l", "-ia"],
        "open": [".", "-a", "-R"],
        // Development
        "git": ["status", "checkout", "push", "diff", "pull", "branch", "add", "commit", "commit -m", "log --oneline", "stash", "fetch", "merge", "rebase", "clone", "switch", "restore", "remote -v"],
        "git stash": ["pop", "list", "push -m", "show", "drop"],
        "git remote": ["-v", "add", "set-url", "remove"],
        "docker": ["ps", "compose", "images", "logs -f", "exec -it", "run --rm -it", "build -t", "stop", "start", "restart", "pull", "rm", "inspect", "stats", "system df"],
        "docker compose": ["up -d", "down", "logs -f", "ps", "build", "pull", "restart", "exec"],
        "kubectl": ["get", "describe", "logs -f", "apply -f", "delete", "exec -it", "rollout", "config", "port-forward", "top"],
        "kubectl get": ["pods", "svc", "deployments", "nodes", "ingress", "events", "all", "pods -A"],
        "kubectl rollout": ["status", "restart", "undo", "history"],
        "helm": ["list", "install", "upgrade --install", "uninstall", "repo update", "status"],
        "terraform": ["init", "plan", "apply", "fmt", "validate", "output", "state list", "destroy"],
        "ansible-playbook": ["-i", "--check", "--diff", "--limit"],
        "npm": ["install", "run", "start", "test", "run dev", "run build", "ci", "outdated"],
        "yarn": ["install", "add", "dev", "build", "test"],
        "pnpm": ["install", "add", "dev", "build", "test"],
        "npx": ["--yes"],
        "node": ["-v", "-e"],
        "python3": ["-m venv .venv", "-m pip install", "-m http.server", "-c", "-V"],
        "pip": ["install", "install -r requirements.txt", "list", "freeze", "show", "uninstall"],
        "pip3": ["install", "install -r requirements.txt", "list", "freeze", "show", "uninstall"],
        "cargo": ["build", "run", "test", "check", "clippy", "fmt", "add"],
        "go": ["run .", "build ./...", "test ./...", "mod tidy", "fmt ./...", "get"],
        "swift": ["build", "test", "run", "package resolve", "package update"],
        "make": ["-j", "-n", "clean", "install", "test"],
        // Services
        "nginx": ["-t", "-s reload", "-T", "-v"],
        "psql": ["-U", "-h", "-d", "-l", "-c"],
        "mysql": ["-u", "-p", "-h", "-e"],
        "redis-cli": ["ping", "info", "monitor", "--scan"],
        "certbot": ["renew", "renew --dry-run", "certificates"],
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

        // Every space may end the command: "docker " and "docker compose " are both keys. sudo's own word is kept as typed.
        let sudo = input.hasPrefix("sudo ") ? "sudo " : ""
        let line = input.dropFirst(sudo.count)
        for space in line.indices where line[space] == " " {
            let cmd = String(line[..<space]), rest = line[line.index(after: space)...]
            for opt in OptionsTable.commands[cmd] ?? [] where opt.hasPrefix(rest) && opt != rest {
                out.append(Suggestion(text: "\(sudo)\(cmd) \(opt)", source: .option))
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
