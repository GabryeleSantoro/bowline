import AppKit
import BowlineCore

/// A parsed file waiting for the user to pick hosts.
struct ImportDraft: Identifiable {
    let id = UUID()
    var source: String
    var preview: ImportPreview
    /// `~/.ssh` also offers its keys and known hosts.
    var isSSHFolder = false
}

enum ExportFormat {
    case sshConfig, csv, csvTemplate
}

extension AppModel {
    func importFromSSHFolder() {
        let dir = FileManager.default.homeDirectoryForCurrentUser.appending(path: ".ssh")
        let config = dir.appending(path: "config")
        guard FileManager.default.fileExists(atPath: config.path) else {
            saveError = "There is no ~/.ssh/config on this Mac."
            return
        }
        Task {
            do {
                let env = Launch.baseEnvironment(ProcessInfo.processInfo.environment)
                show(ImportDraft(source: "~/.ssh", preview: try await SSHConfigImport.load(config: config, sshDir: dir, environment: env),
                                 isSSHFolder: true))
            } catch {
                saveError = "Couldn't read ~/.ssh/config: \(error)"
            }
        }
    }

    func importFromFile() {
        let panel = NSOpenPanel()
        panel.message = "Choose a CSV, PuTTY (.reg), MobaXterm (.mobaconf, .mxtsessions) or SecureCRT (.xml) file"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            // One byte over the limit is enough for `parse` to refuse it.
            let file = try FileHandle(forReadingFrom: url)
            defer { try? file.close() }
            let data = try file.read(upToCount: ImportFile.maxBytes + 1) ?? Data()
            show(ImportDraft(source: url.lastPathComponent, preview: try ImportFile.parse(data)))
        } catch let error as ToolError {
            saveError = error.message
        } catch {
            saveError = "Couldn't read \(url.lastPathComponent): \(error.localizedDescription)"
        }
    }

    private func show(_ draft: ImportDraft) {
        if draft.preview.hosts.isEmpty, draft.preview.skipped.isEmpty {
            saveError = "No hosts found in \(draft.source)."
        } else {
            importDraft = draft
        }
    }

    /// Adds the selected hosts, with the keys they use and `~/.ssh/known_hosts` when asked. Returns what went wrong:
    /// a key that can't be read never stops its host from being imported.
    func commit(_ draft: ImportDraft, selected: Set<UUID>, keys: Bool, knownHosts: Bool) async -> [String] {
        var problems: [String] = []
        var keyIDs: [String: UUID] = [:]
        if keys {
            let adding = vault.additions(draft.preview, selected: selected)
            for path in Set(draft.preview.hosts.filter { adding.contains($0.id) }.compactMap(\.keyFile)).sorted() {
                do { keyIDs[path] = try await importKeyFile(path) } catch { problems.append("Key \(path): \(error)") }
            }
        }
        var v = vault
        v.apply(draft.preview, selected: selected, keys: keyIDs)
        vault = v
        if knownHosts, FileManager.default.fileExists(atPath: NSHomeDirectory() + "/.ssh/known_hosts") {
            do { _ = try importSystemKnownHosts() } catch { problems.append("Known hosts: \(error.localizedDescription)") }
        }
        return problems
    }

    /// The vault key for a private key file, added if the vault lacks it. An encrypted key is stored as it is and asks
    /// for its passphrase on first use.
    private func importKeyFile(_ path: String) async throws -> UUID {
        let file = try FileHandle(forReadingFrom: URL(filePath: path))
        defer { try? file.close() }
        let limit = 64 * 1024
        guard let data = try file.read(upToCount: limit + 1), data.count <= limit, let text = String(data: data, encoding: .utf8),
              text.contains("PRIVATE KEY") || PPK.isPPK(text) else { throw ToolError(message: "This isn't a private key.") }
        let label = URL(filePath: path).lastPathComponent
        var publicKey = KeyTool.embeddedPublicKey(text)
        if publicKey == nil, KeyTool.isEncrypted(text), let pub = try? String(contentsOfFile: path + ".pub", encoding: .utf8) {
            publicKey = KeyTool.publicKeyFields(pub)
        }
        if let publicKey {
            if let known = vault.keys.first(where: { $0.publicKey == publicKey }) { return known.id }
            if KeyTool.isEncrypted(text) {
                let key = SSHKey(label: label, privateKey: KeyTool.normalize(text), publicKey: publicKey)
                vault.keys.append(key)
                return key.id
            }
        }
        let key = try await importKey(label: label, privateKey: text, passphrase: nil, savePassphrase: false)
        if let known = vault.keys.first(where: { $0.publicKey == key.publicKey && $0.id != key.id }) {
            vault.keys.removeAll { $0.id == key.id }
            return known.id
        }
        return key.id
    }

    // MARK: Export

    func exportHosts(_ format: ExportFormat) {
        let name: String, text: String
        var skipped: [SkippedImport] = []
        switch format {
        case .sshConfig: (name, (text, skipped)) = ("bowline_ssh_config", SSHConfigExport.render(vault))
        case .csv: (name, text) = ("bowline-hosts.csv", CSVHosts.render(vault))
        case .csvTemplate: (name, text) = ("bowline-template.csv", CSVHosts.template)
        }
        let panel = NSSavePanel()
        panel.nameFieldStringValue = name
        if format != .csvTemplate { panel.message = "Passwords and private keys are not included." }
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            try Data(text.utf8).write(to: url, options: .atomic)
            try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
        } catch {
            saveError = "Couldn't save \(url.lastPathComponent): \(error.localizedDescription)"
            return
        }
        guard !skipped.isEmpty else { return }
        let alert = NSAlert()
        alert.messageText = skipped.count == 1 ? "1 host was left out" : "\(skipped.count) hosts were left out"
        alert.informativeText = skipped.prefix(15).map { "\($0.name): \($0.reason)" }.joined(separator: "\n")
            + (skipped.count > 15 ? "\n…" : "")
        alert.runModal()
    }
}
