import Foundation

/// Where Bowline keeps its files. Sockets live under `run`, whose path must stay short:
/// a unix socket path is capped at 103 bytes, and OpenSSH appends a 17-char temp suffix
/// to `ControlPath` (`<run>/cm/<40-hex %C>`).
public struct RuntimePaths: Sendable, Equatable {
    public let support: URL
    public let run: URL

    public init(support: URL, run: URL) {
        self.support = support
        self.run = run
    }

    public var vault: URL { support.appending(path: "vault.sealed") }
    public var vaultBackup: URL { support.appending(path: "vault.sealed.bak") }
    public var knownHosts: URL { support.appending(path: "known_hosts") }
    public var askpassSocket: URL { run.appending(path: "askpass.sock") }
    public var agentSocket: URL { run.appending(path: "agent.sock") }
    /// Public halves only (`<uuid>.pub`, `<uuid>-cert.pub`); private keys never leave the vault and the agent.
    public var keysDir: URL { support.appending(path: "keys") }
    public func publicKeyFile(for id: UUID) -> URL { keysDir.appending(path: id.uuidString.lowercased() + ".pub") }
    public func certificateFile(for id: UUID) -> URL { keysDir.appending(path: id.uuidString.lowercased() + "-cert.pub") }
    /// Sealed session logs (`<date>-<id>.bwlog`) and their bookmark sidecars.
    public var logsDir: URL { support.appending(path: "logs") }
    public var controlDir: URL { run.appending(path: "cm") }
    public var sessionsDir: URL { run.appending(path: "sessions") }

    static let maxRunPathLength = 103 - "/cm/".count - 40 - 17

    public static func make(home: URL, support: URL, uid: UInt32) -> RuntimePaths {
        let preferred = home.appending(path: ".bowline/run")
        let run = preferred.path.utf8.count <= maxRunPathLength ? preferred : URL(filePath: "/tmp/bowline-\(uid)")
        return RuntimePaths(support: support, run: run)
    }

    public static var standard: RuntimePaths {
        let fm = FileManager.default
        let support = fm.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appending(path: "Bowline")
        return make(home: fm.homeDirectoryForCurrentUser, support: support, uid: getuid())
    }

    /// Creates every directory with mode 0700, re-tightening any that already exist.
    public func prepare() throws {
        let fm = FileManager.default
        for dir in [support, keysDir, logsDir, run, controlDir, sessionsDir] {
            try fm.createDirectory(at: dir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            try fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: dir.path)
        }
    }
}
