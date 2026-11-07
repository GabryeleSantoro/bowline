import AppKit
import BowlineCore
import Observation

typealias Host = BowlineCore.Host

enum TabSelection: Hashable {
    case vault
    case session(UUID)
}

struct HostDraft: Identifiable {
    let id = UUID()
    var host: Host
    var isNew: Bool
}

struct GroupDraft: Identifiable {
    let id = UUID()
    var group: HostGroup
    var isNew: Bool
}

struct PendingPrompt: Identifiable {
    let id = UUID()
    let sessionID: UUID?
    let sessionTitle: String
    let hostID: UUID?
    let kind: PromptKind
    let message: String
    let reply: (String?) -> Void
}

/// One askpass token. Prompts the policy can't answer reach the user only when a live session owns the token;
/// background work (generate, import, export) gets a cancel instead, so it never waits on a dialog.
struct AuthEntry {
    var policy: AutoAnswerPolicy
    let sessionID: UUID?
    /// Replaces ssh-add's "(stdin)" in the dialog text, e.g. `key “deploy”`.
    let subject: String?
}

@MainActor @Observable
final class AppModel {
    static let shared = AppModel()

    var vault = VaultData() { didSet { scheduleSave() } }
    var loadError: String?
    var saveError: String?
    var sessions: [TerminalSession] = []
    var selection: TabSelection = .vault
    var prompts: [PendingPrompt] = []
    var hostDraft: HostDraft?
    var groupDraft: GroupDraft?
    var searchFocusRequest = 0

    @ObservationIgnored let paths = RuntimePaths.standard
    @ObservationIgnored private var store: VaultStore?
    @ObservationIgnored private var saveTask: Task<Void, Never>?
    @ObservationIgnored private(set) var askpass: AskpassServer?
    @ObservationIgnored private var auth: [String: AuthEntry] = [:]
    @ObservationIgnored var agentTask: Task<SSHAgent, Error>?
    @ObservationIgnored var agent: SSHAgent?
    @ObservationIgnored var loadedKeys: Set<UUID> = []
    @ObservationIgnored var keyLoads: [UUID: Task<Void, Error>] = [:]

    private init() {
        do {
            try paths.prepare()
            let store = VaultStore(fileURL: paths.vault, backupURL: paths.vaultBackup, key: try Keychain.vaultKey())
            vault = try store.load()
            self.store = store // set last: a failed load leaves `store` nil, so nothing ever overwrites the file
        } catch VaultError.corrupt {
            loadError = "The vault at \(paths.vault.path) could not be decrypted. It was left untouched."
        } catch {
            loadError = "The vault could not be opened: \(error)"
        }
        do {
            askpass = try AskpassServer(path: paths.askpassSocket.path) { [weak self] request in
                await self?.handleAskpass(request) ?? AskpassResponse(answer: nil)
            }
        } catch {
            saveError = "Password prompts are unavailable: \(error)"
        }
        let socket = paths.agentSocket.path
        agentTask = Task { [weak self] in
            let agent = try await SSHAgent.start(socket: socket)
            self?.agent = agent
            return agent
        }
    }

    // MARK: Vault

    private func scheduleSave() {
        guard let store else { return }
        saveTask?.cancel()
        let snapshot = vault
        saveTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(300))
            guard !Task.isCancelled else { return }
            do { try store.save(snapshot) } catch { self?.saveError = "Saving the vault failed: \(error)" }
        }
    }

    func upsert(_ host: Host) {
        if let i = vault.hosts.firstIndex(where: { $0.id == host.id }) { vault.hosts[i] = host } else { vault.hosts.append(host) }
    }

    func upsert(_ group: HostGroup) {
        if let i = vault.groups.firstIndex(where: { $0.id == group.id }) { vault.groups[i] = group } else { vault.groups.append(group) }
    }

    func deleteHosts(_ ids: Set<UUID>) {
        vault.hosts.removeAll { ids.contains($0.id) }
    }

    /// Removes a group; its hosts and subgroups move up to its parent.
    func deleteGroup(_ id: UUID) {
        guard let group = vault.groups.first(where: { $0.id == id }) else { return }
        var v = vault
        for i in v.hosts.indices where v.hosts[i].groupID == id { v.hosts[i].groupID = group.parentID }
        for i in v.groups.indices where v.groups[i].parentID == id { v.groups[i].parentID = group.parentID }
        v.groups.removeAll { $0.id == id }
        vault = v
    }

    func move(hosts ids: [UUID], to groupID: UUID?) {
        var v = vault
        for i in v.hosts.indices where ids.contains(v.hosts[i].id) { v.hosts[i].groupID = groupID }
        vault = v
    }

    func duplicate(_ host: Host) {
        var copy = host
        copy.id = UUID()
        copy.label += " copy"
        vault.hosts.append(copy)
    }

    func savePassword(_ password: String, forHost id: UUID) {
        guard let i = vault.hosts.firstIndex(where: { $0.id == id }) else { return }
        vault.hosts[i].settings.password = password
    }

    func sshCommand(for host: Host) -> String {
        let r = vault.resolve(host)
        let target = r.username.map { "\($0)@\(r.address)" } ?? r.address
        return r.port == VaultData.defaultPort ? "ssh \(target)" : "ssh -p \(r.port) \(target)"
    }

    // MARK: Sessions & tabs

    func connect(_ host: Host) {
        let session = TerminalSession(title: host.displayName, hostID: host.id,
                                      kind: .ssh(vault.resolve(host), alias: SSHConfig.alias(for: host.id)), model: self)
        open(session)
    }

    func connect(group id: UUID) {
        for host in vault.hosts(inGroup: id, query: "", tags: []) { connect(host) }
    }

    func openLocalTerminal() {
        let shell = UserDefaults.standard.string(forKey: "localShell").flatMap { $0.isEmpty ? nil : $0 }
            ?? ProcessInfo.processInfo.environment["SHELL"] ?? "/bin/zsh"
        open(TerminalSession(title: "Local", hostID: nil, kind: .local(shell: shell), model: self))
    }

    private func open(_ session: TerminalSession) {
        sessions.append(session)
        selection = .session(session.id)
        session.start()
    }

    func close(_ id: UUID) {
        guard let i = sessions.firstIndex(where: { $0.id == id }) else { return }
        sessions[i].terminate()
        sessions.remove(at: i)
        for p in prompts where p.sessionID == id { answer(p, with: nil) }
        if selection == .session(id) {
            selection = sessions.indices.contains(i) ? .session(sessions[i].id) : sessions.last.map { .session($0.id) } ?? .vault
        }
    }

    func closeCurrentTab() {
        if case let .session(id) = selection {
            close(id)
        } else if sessions.isEmpty {
            NSApp.keyWindow?.performClose(nil)
        } else {
            NSSound.beep() // closing the window would kill the open sessions
        }
    }

    var tabs: [TabSelection] { [.vault] + sessions.map { .session($0.id) } }

    func selectTab(at index: Int) {
        if tabs.indices.contains(index) { selection = tabs[index] }
    }

    func selectAdjacentTab(_ delta: Int) {
        guard let i = tabs.firstIndex(of: selection) else { return }
        selection = tabs[(i + delta + tabs.count) % tabs.count]
    }

    func showVault(focusSearch: Bool) {
        selection = .vault
        if focusSearch { searchFocusRequest += 1 }
    }

    func shutdown() {
        saveTask?.cancel()
        if let store, loadError == nil { try? store.save(vault) }
        sessions.forEach { $0.terminate() }
        askpass?.stop()
        agent?.stop()
    }

    // MARK: Askpass broker

    func registerAuth(_ policy: AutoAnswerPolicy, session: UUID?, subject: String? = nil) -> String {
        let token = UUID().uuidString + UUID().uuidString
        auth[token] = AuthEntry(policy: policy, sessionID: session, subject: subject)
        return token
    }

    func askpassEnv(token: String) -> AskpassEnv {
        AskpassEnv(executable: Bundle.main.executablePath ?? CommandLine.arguments[0],
                   socket: paths.askpassSocket.path, token: token)
    }

    /// Environment for ssh-keygen / ssh-add / a one-off ssh: the allow-listed parent env plus askpass.
    func toolEnvironment(token: String) -> [String: String] {
        Launch.baseEnvironment(ProcessInfo.processInfo.environment).merging(askpassEnv(token: token).variables) { $1 }
    }

    func unregisterAuth(_ token: String) {
        auth[token] = nil
    }

    private func handleAskpass(_ request: AskpassRequest) async -> AskpassResponse {
        guard var entry = auth[request.token] else { return AskpassResponse(answer: nil) }
        let kind = PromptKind.classify(request.prompt)
        if let answer = entry.policy.autoAnswer(kind) {
            auth[request.token] = entry
            return AskpassResponse(answer: answer)
        }
        guard let session = sessions.first(where: { $0.id == entry.sessionID }) else { return AskpassResponse(answer: nil) }
        selection = .session(session.id)
        let message = entry.subject.map { request.prompt.replacingOccurrences(of: "(stdin)", with: $0) } ?? request.prompt
        let answer: String? = await withCheckedContinuation { continuation in
            prompts.append(PendingPrompt(sessionID: session.id, sessionTitle: session.title, hostID: session.hostID,
                                         kind: kind, message: message) { continuation.resume(returning: $0) })
        }
        return AskpassResponse(answer: answer)
    }

    func answer(_ prompt: PendingPrompt, with value: String?) {
        guard let i = prompts.firstIndex(where: { $0.id == prompt.id }) else { return }
        prompts.remove(at: i)
        prompt.reply(value)
    }
}
