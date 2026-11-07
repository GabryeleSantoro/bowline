import Foundation

/// A private ssh-agent for vault keys. It runs as `ssh-agent -a <socket> /bin/cat`: the agent forks,
/// its parent becomes `cat` reading a pipe we hold, and the agent exits within 10 s once `cat` is gone.
/// So when the app quits or crashes, the pipe closes and no orphan agent keeps keys in memory.
public final class SSHAgent: @unchecked Sendable {
    public let socket: String
    private let process: Process
    private let lifeline: Pipe

    private init(socket: String, process: Process, lifeline: Pipe) {
        self.socket = socket
        self.process = process
        self.lifeline = lifeline
    }

    public static func start(socket: String) async throws -> SSHAgent {
        unlink(socket)
        let p = Process()
        p.executableURL = URL(filePath: "/usr/bin/ssh-agent")
        p.arguments = ["-a", socket, "/bin/cat"]
        let lifeline = Pipe()
        p.standardInput = lifeline
        p.standardOutput = FileHandle.nullDevice
        p.standardError = FileHandle.nullDevice
        try p.run()
        for _ in 0..<40 {
            if let fd = try? UnixSocket.connect(path: socket) {
                close(fd)
                return SSHAgent(socket: socket, process: p, lifeline: lifeline)
            }
            try await Task.sleep(for: .milliseconds(50))
        }
        p.terminate()
        throw ToolError(message: "ssh-agent did not start")
    }

    /// Wipes the keys at once, then lets the agent exit (it notices within 10 s).
    public func stop() {
        let wipe = Process()
        wipe.executableURL = URL(filePath: "/usr/bin/ssh-add")
        wipe.arguments = ["-D"]
        wipe.environment = ["SSH_AUTH_SOCK": socket]
        wipe.standardOutput = FileHandle.nullDevice
        wipe.standardError = FileHandle.nullDevice
        if (try? wipe.run()) != nil { wipe.waitUntilExit() }
        process.terminate()
    }

    /// Loads a key from stdin. `environment` carries the askpass that answers its passphrase.
    public func add(privateKey: String, environment: [String: String]) async throws {
        let r = try await Tool.run("/usr/bin/ssh-add", ["-q", "-"], stdin: Data(KeyTool.normalize(privateKey).utf8),
                                   environment: environment.merging(["SSH_AUTH_SOCK": socket]) { $1 })
        // ssh-add gives up silently when the passphrase prompt is cancelled or answered empty.
        if r.status != 0, r.stderr.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            throw ToolError(message: "Wrong or missing passphrase.")
        }
        _ = try r.checked()
    }

    public func remove(publicKeyFile: String) async throws {
        _ = try await Tool.run("/usr/bin/ssh-add", ["-q", "-d", publicKeyFile], environment: ["SSH_AUTH_SOCK": socket]).checked()
    }

    /// `type base64` for each loaded key.
    public func publicKeys() async throws -> [String] {
        let r = try await Tool.run("/usr/bin/ssh-add", ["-L"], environment: ["SSH_AUTH_SOCK": socket])
        if r.status == 1 { return [] } // "The agent has no identities."
        return try r.checked().stdout.split(separator: "\n").map { KeyTool.publicKeyFields(String($0)) }
    }
}
