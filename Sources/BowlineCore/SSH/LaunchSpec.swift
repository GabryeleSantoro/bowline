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

    public static func ssh(configFile: URL, alias: String, askpass: AskpassEnv, base: [String: String]) -> LaunchSpec {
        var env = terminalEnvironment(base)
        env["SSH_ASKPASS"] = askpass.executable
        env["SSH_ASKPASS_REQUIRE"] = "force"
        env["BASTION_ASKPASS_SOCK"] = askpass.socket
        env["BASTION_ASKPASS_TOKEN"] = askpass.token
        return LaunchSpec(executable: "/usr/bin/ssh", args: ["-F", configFile.path, alias], environment: env, execName: nil)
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
