import BowlineCore
import Foundation

/// Keys, identities, the private agent, key export and known hosts.
extension AppModel {
    // MARK: Session configs

    /// Writes `<run>/sessions/<name>.conf` (0600) and the public key files it points at (host and jump hops).
    func writeSessionConfig(_ c: ResolvedConnection, alias: String, name: String) throws -> URL {
        for key in c.chain.compactMap(\.key) { try KeyTool.writePublicFiles(for: key, paths: paths) }
        let text = try SSHConfig.render(c, alias: alias, paths: paths)
        let file = paths.sessionsDir.appending(path: "\(name).conf")
        guard FileManager.default.createFile(atPath: file.path, contents: Data(text.utf8),
                                             attributes: [.posixPermissions: 0o600]) else {
            throw CocoaError(.fileWriteUnknown)
        }
        return file
    }

    /// Runs `body` with an askpass environment backed by a temporary token.
    private func withToken<T>(_ policy: AutoAnswerPolicy, session: UUID? = nil, subject: String? = nil,
                              _ body: ([String: String]) async throws -> T) async throws -> T {
        let token = registerAuth(policy, session: session, subject: subject)
        defer { unregisterAuth(token) }
        return try await body(toolEnvironment(token: token))
    }

    // MARK: Agent

    /// The keys of the host and of every jump hop, in chain order.
    func ensureKeysLoaded(for c: ResolvedConnection, session: UUID?) async throws {
        for key in c.chain.compactMap(\.key) { try await ensureKeyLoaded(key, session: session) }
    }

    /// Loads a key into the private agent once per app run. Concurrent callers share one load,
    /// so a group Quick Connect asks for an unsaved passphrase once.
    func ensureKeyLoaded(_ key: SSHKey, session: UUID?) async throws {
        if loadedKeys.contains(key.id) { return }
        if let pending = keyLoads[key.id] { return try await pending.value }
        let task = Task { @MainActor in
            guard let agentTask else { throw ToolError(message: "The key agent is not running.") }
            let agent = try await agentTask.value
            try await withToken(AutoAnswerPolicy(passphrase: key.passphrase), session: session, subject: "key “\(key.label)”") { env in
                try await agent.add(privateKey: key.privateKey, environment: env)
            }
        }
        keyLoads[key.id] = task
        defer { keyLoads[key.id] = nil }
        try await task.value
        loadedKeys.insert(key.id)
    }

    // MARK: Keys

    /// ssh-keygen always writes an encrypted file: with no passphrase from the user, a random one is generated and saved.
    func generateKey(_ kind: KeyKind, label: String, passphrase: String?, savePassphrase: Bool) async throws -> SSHKey {
        guard askpass != nil else {
            throw ToolError(message: "Key generation needs Bowline's prompt service, which failed to start.")
        }
        let chosen = passphrase.flatMap { $0.isEmpty ? nil : $0 }
        let secret = chosen ?? Self.randomPassphrase()
        let result = try await withToken(AutoAnswerPolicy(passphrase: secret)) { env in
            try await KeyTool.generate(kind, comment: label, environment: env)
        }
        let key = SSHKey(label: label, privateKey: result.privateKey, publicKey: result.publicKey,
                         passphrase: chosen == nil || savePassphrase ? secret : nil)
        vault.keys.append(key)
        return key
    }

    func importKey(label: String, privateKey: String, passphrase: String?, savePassphrase: Bool) async throws -> SSHKey {
        let privateKey = PPK.isPPK(privateKey) ? try PPK.openSSH(privateKey) : privateKey
        let secret = passphrase.flatMap { $0.isEmpty ? nil : $0 }
        let scratch = paths.run.appending(path: "scratch-\(UUID().uuidString.prefix(8).lowercased()).sock").path
        let publicKey = try await withToken(AutoAnswerPolicy(passphrase: secret)) { env in
            try await KeyTool.publicKey(of: privateKey, scratchSocket: scratch, environment: env)
        }
        let key = SSHKey(label: label, privateKey: KeyTool.normalize(privateKey), publicKey: publicKey,
                         passphrase: savePassphrase ? secret : nil)
        vault.keys.append(key)
        return key
    }

    func upsert(_ key: SSHKey) {
        if let i = vault.keys.firstIndex(where: { $0.id == key.id }) { vault.keys[i] = key } else { vault.keys.append(key) }
    }

    /// Removes the key everywhere: vault references, the agent, and its public files.
    func deleteKey(_ id: UUID) {
        let pub = paths.publicKeyFile(for: id)
        let cert = paths.certificateFile(for: id)
        let agent = loadedKeys.remove(id) != nil ? agent : nil
        Task {
            try? await agent?.remove(publicKeyFile: pub.path)
            try? FileManager.default.removeItem(at: pub)
            try? FileManager.default.removeItem(at: cert)
        }
        vault.removeKey(id)
    }

    static func randomPassphrase() -> String {
        let chars = Array("abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789")
        var rng = SystemRandomNumberGenerator()
        return String((0..<32).map { _ in chars.randomElement(using: &rng)! })
    }

    /// Appends the key to the host's authorized_keys over ssh. Runs without dialogs: it needs an open session
    /// (ControlMaster), a saved password or a key, plus a known host key. Then optionally attaches the key.
    func exportKey(_ keyID: UUID, toHost hostID: UUID, path: String, attach: Bool) async throws {
        guard let key = vault.keys.first(where: { $0.id == keyID }),
              let host = vault.hosts.first(where: { $0.id == hostID }) else { return }
        let input = try KeyExport.input(path: path, publicKey: key.publicKey)
        let connection = vault.resolve(host)
        let alias = SSHConfig.alias(for: host.id)
        let conf = try writeSessionConfig(connection, alias: alias, name: "export-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: conf) }
        try await ensureKeysLoaded(for: connection, session: nil)
        _ = try await withToken(AutoAnswerPolicy(connection: connection)) { env in
            try await Tool.run("/usr/bin/ssh", ["-F", conf.path, alias, KeyExport.remoteCommand], stdin: input, environment: env).checked()
        }
        if attach, let i = vault.hosts.firstIndex(where: { $0.id == hostID }) { vault.hosts[i].settings.keyID = keyID }
    }

    // MARK: Identities

    func upsert(_ identity: Identity) {
        if let i = vault.identities.firstIndex(where: { $0.id == identity.id }) {
            vault.identities[i] = identity
        } else {
            vault.identities.append(identity)
        }
    }

    func deleteIdentity(_ id: UUID) {
        vault.removeIdentity(id)
    }

    // MARK: Known hosts

    func knownHosts() -> [KnownHostEntry] {
        KnownHosts.parse(knownHostsText())
    }

    /// Matches entries by content, not line number: ssh may have appended lines since the list was read.
    func removeKnownHosts(_ entries: [KnownHostEntry]) throws {
        func identity(_ e: KnownHostEntry) -> [String] { [e.marker ?? "", e.hosts, e.keyType, e.key] }
        let doomed = Set(entries.map(identity))
        let text = knownHostsText()
        let ids = Set(KnownHosts.parse(text).filter { doomed.contains(identity($0)) }.map(\.id))
        try writeKnownHosts(KnownHosts.removing(ids, from: text))
    }

    /// Copies entries from `~/.ssh/known_hosts` that Bowline's file lacks; returns how many.
    func importSystemKnownHosts() throws -> Int {
        let file = FileManager.default.homeDirectoryForCurrentUser.appending(path: ".ssh/known_hosts")
        let merged = KnownHosts.merging(try String(contentsOf: file, encoding: .utf8), into: knownHostsText())
        if merged.added > 0 { try writeKnownHosts(merged.text) }
        return merged.added
    }

    private func knownHostsText() -> String {
        (try? String(contentsOf: paths.knownHosts, encoding: .utf8)) ?? ""
    }

    private func writeKnownHosts(_ text: String) throws {
        try Data(text.utf8).write(to: paths.knownHosts, options: .atomic)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: paths.knownHosts.path)
    }
}
