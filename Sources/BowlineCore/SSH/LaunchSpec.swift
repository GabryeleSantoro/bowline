import Foundation

public struct LaunchSpec: Equatable, Sendable {
    public var executable: String
    public var args: [String]
    public var environment: [String: String]
    public var execName: String?

    /// `KEY=VALUE` strings, the form SwiftTerm's `startProcess` takes.
    public var environmentList: [String] {
        environment.map { "\($0.key)=\($0.value)" }.sorted()
    }
}

/// How ssh reaches the app's askpass broker. Carries no secret: the token only identifies the session.
public struct AskpassEnv: Sendable {
    public var executable: String
    public var socket: String
    public var token: String

    public init(executable: String, socket: String, token: String) {
        self.executable = executable
        self.socket = socket
        self.token = token
    }

    /// What ssh, ssh-add and ssh-keygen need in their environment to ask the broker.
    public var variables: [String: String] {
        ["SSH_ASKPASS": executable, "SSH_ASKPASS_REQUIRE": "force",
         "BOWLINE_ASKPASS_SOCK": socket, "BOWLINE_ASKPASS_TOKEN": token]
    }
}

public enum Launch {
    static let allowed = ["HOME", "USER", "LOGNAME", "PATH", "SHELL", "TMPDIR", "LANG", "LC_ALL", "LC_CTYPE", "SSH_AUTH_SOCK"]

    /// The parent environment reduced to an allow-list. Apps launched from Finder lack LANG
    /// and have a minimal PATH, so both get sane defaults.
    public static func baseEnvironment(_ process: [String: String]) -> [String: String] {
        var env = process.filter { allowed.contains($0.key) }
        env["LANG"] = env["LANG"] ?? "en_US.UTF-8"
        env["PATH"] = env["PATH"] ?? "/usr/bin:/bin:/usr/sbin:/sbin"
        return env
    }

    /// `verbose` adds `-v`: ssh's debug log then prints into the terminal itself.
    public static func ssh(configFile: URL, alias: String, askpass: AskpassEnv, base: [String: String],
                           verbose: Bool = false) -> LaunchSpec {
        let env = terminalEnvironment(base).merging(askpass.variables) { $1 }
        return LaunchSpec(executable: "/usr/bin/ssh", args: (verbose ? ["-v"] : []) + ["-F", configFile.path, alias],
                          environment: env, execName: nil)
    }

    /// The SFTP subsystem over pipes (no PTY), the way `sftp` itself starts ssh. Reuses an open session's ControlMaster.
    public static func sftp(configFile: URL, alias: String, askpass: AskpassEnv, base: [String: String]) -> LaunchSpec {
        LaunchSpec(executable: "/usr/bin/ssh",
                   args: ["-F", configFile.path, "-o", "ForwardAgent=no", "-o", "ClearAllForwardings=yes", "-s", alias, "sftp"],
                   environment: base.merging(askpass.variables) { $1 }, execName: nil)
    }

    /// One forwarding rule as its own `ssh -N` connection. `ControlPath=none` keeps it off the terminals' master, so
    /// stopping it never touches a session. VERBOSE prints "Authenticated to …", which tells the app the tunnel is up.
    public static func forward(configFile: URL, alias: String, rule: PortForward, askpass: AskpassEnv,
                               base: [String: String]) throws -> LaunchSpec {
        try LaunchSpec(executable: "/usr/bin/ssh",
                   args: ["-F", configFile.path, "-N", "-o", "ExitOnForwardFailure=yes", "-o", "ControlPath=none",
                          "-o", "LogLevel=VERBOSE"] + rule.argument() + [alias],
                   environment: base.merging(askpass.variables) { $1 }, execName: nil)
    }

    /// Homebrew's mosh, if installed. Never bundled (GPL).
    public static var moshPath: String? {
        ["/opt/homebrew/bin/mosh", "/usr/local/bin/mosh"].first(where: FileManager.default.isExecutableFile)
    }

    /// mosh signs in with our ssh and config, then starts `mosh-client`, which it finds on PATH next to itself.
    /// ponytail: mosh replaces the ProxyCommand, so jump chains and proxies don't apply to mosh hosts.
    public static func mosh(_ mosh: String, configFile: URL, alias: String, askpass: AskpassEnv, base: [String: String]) -> LaunchSpec {
        var env = terminalEnvironment(base).merging(askpass.variables) { $1 }
        env["PATH"] = URL(filePath: mosh).deletingLastPathComponent().path + ":" + (env["PATH"] ?? "")
        let conf = "'" + configFile.path.replacingOccurrences(of: "'", with: "'\\''") + "'" // mosh splits --ssh like a shell
        return LaunchSpec(executable: mosh, args: ["--ssh=/usr/bin/ssh -F \(conf)", "--", alias], environment: env, execName: nil)
    }

    /// Bowline itself as a telnet or serial relay (`Bridge`).
    public static func bridge(_ executable: String, _ args: [String], base: [String: String]) -> LaunchSpec {
        LaunchSpec(executable: executable, args: args, environment: terminalEnvironment(base), execName: nil)
    }

    public static func localShell(_ shell: String, base: [String: String]) -> LaunchSpec {
        let name = "-" + URL(filePath: shell).lastPathComponent
        return LaunchSpec(executable: shell, args: [], environment: terminalEnvironment(base), execName: name)
    }

    static func terminalEnvironment(_ base: [String: String]) -> [String: String] {
        var env = base
        env["TERM"] = "xterm-256color"
        env["COLORTERM"] = "truecolor"
        return env
    }
}
