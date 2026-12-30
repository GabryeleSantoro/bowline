import AppKit
import BowlineCore
import CryptoKit
import Observation

typealias Host = BowlineCore.Host

enum TabSelection: Hashable {
    case vault
    case sftp
    case tab(UUID)
}

/// A terminal tab: one or more sessions laid out as split panes.
struct TerminalTab: Identifiable {
    let id = UUID()
    /// Set by Rename; `nil` = the focused pane's title.
    var name: String?
    var layout: PaneLayout
    var focus: UUID
    var broadcast = false
    /// Shows only the focused pane; the others keep running.
    var zoomed = false
}

enum PaletteScope {
    case all
    case tabs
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
    /// Seals session logs; the vault's key.
    @ObservationIgnored var logKey: SymmetricKey?
    var logEntries: [LogEntry] = []
    var saveError: String?
    var sessions: [TerminalSession] = []
    var tabs: [TerminalTab] = []
    var selection: TabSelection = .vault { didSet { if let p = focusedPane { p.hasActivity = false } } }
    var palette: PaletteScope?
    var prompts: [PendingPrompt] = []
    var hostDraft: HostDraft?
    var groupDraft: GroupDraft?
    var snippetDraft: SnippetDraft?
    var importDraft: ImportDraft?
    var showSnippets = false
    var showSerial = false
    /// The serial settings last connected with, so the sheet reopens with them.
    var lastSerial: SerialConfig?
    var searchFocusRequest = 0
    /// The Vault screen's sidebar selection.
    var sidebar: SidebarItem? = .all
    /// The SFTP tab: left starts on this Mac, right on a host picker.
    let filePanes = [FilePane(), FilePane()]
    var transfers: [TransferJob] = []
    var edits: [EditedFile] = []
    var conflict: ConflictPrompt?
    /// Started port-forwarding rules, by rule id.
    var forwardRuns: [UUID: ForwardRun] = [:]
    /// The optional command bar under the terminal (⌘;). Off by default. Hiding it (⌘;, Esc) gives the pane focus back.
    var showCommandBar = false { didSet { if oldValue, !showCommandBar { focusTerminal() } } }
    var barMode = BarMode.command
    /// Bumped to give an AI bar that is already open the keyboard.
    var barFocusRequest = 0
    /// The AI field has the keyboard, or is about to: a pane becoming active leaves it there.
    @ObservationIgnored var aiBarFocused = false
    /// Pane and time of the last bar-sent `sudo` command: the only time the fill chip may show. Holds no secret.
    var sudoArm = SudoArm()
    var history = HistoryStore()
    /// `history.sealed` exists but could not be read: never save over it.
    @ObservationIgnored var historyReadOnly = false
    var gate = AutocompleteGate(disabledUntil: AppModel.storedDisabledUntil())
    /// Text for the command bar to pick up (History tab, Paste into bar).
    var barDraft: String?

    @ObservationIgnored let paths = RuntimePaths.standard
    @ObservationIgnored private var store: VaultStore?
    @ObservationIgnored private var saveTask: Task<Void, Never>?
    @ObservationIgnored private(set) var askpass: AskpassServer?
    @ObservationIgnored private var auth: [String: AuthEntry] = [:]
    @ObservationIgnored var agentTask: Task<SSHAgent, Error>?
    @ObservationIgnored var agent: SSHAgent?
    @ObservationIgnored var loadedKeys: Set<UUID> = []
    @ObservationIgnored var keyLoads: [UUID: Task<Void, Error>] = [:]
    @ObservationIgnored var editWatch: Task<Void, Never>?

    private init() {
        do {
            try paths.prepare()
            let key = try Keychain.vaultKey()
            logKey = key
            loadHistory(key: key)
            let store = VaultStore(fileURL: paths.vault, backupURL: paths.vaultBackup, key: key)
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
        NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            // ⌘ shortcuts belong to the menu; everything else (incl. ⌃C) is broadcast.
            if !event.modifierFlags.contains(.command) {
                MainActor.assumeIsolated { (NSApp.keyWindow?.firstResponder as? TermView)?.mirror(event) }
            }
            return event
        }
        let socket = paths.agentSocket.path
        agentTask = Task { [weak self] in
            let agent = try await SSHAgent.start(socket: socket)
            self?.agent = agent
            return agent
        }
        open(.local, in: filePanes[0])
        startAutoForwards()
        restoreLastSession()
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

    func makeSession(_ host: Host, verbose: Bool = false) -> TerminalSession {
        TerminalSession(title: host.displayName, hostID: host.id,
                        kind: .host(vault.resolve(host), alias: SSHConfig.alias(for: host.id)), model: self, verbose: verbose)
    }

    func connect(_ host: Host, verbose: Bool = false) {
        openTab([makeSession(host, verbose: verbose)])
    }

    func openSerial(_ config: SerialConfig) {
        lastSerial = config
        let name = URL(filePath: config.path).lastPathComponent
        openTab([TerminalSession(title: name.hasPrefix("cu.") ? String(name.dropFirst(3)) : name, hostID: nil,
                                 kind: .serial(config), model: self)])
    }

    func connect(group id: UUID) {
        for host in vault.hosts(inGroup: id, query: "", tags: []) { connect(host) }
    }

    /// One tab with a pane per host (first 16).
    func connectInSplit(_ hosts: [Host]) {
        openTab(hosts.prefix(PaneLayout.maxPanes).map { makeSession($0) })
    }

    func openLocalTerminal() {
        openTab([localSession()])
    }

    func localSession(directory: String? = nil) -> TerminalSession {
        let shell = UserDefaults.standard.string(forKey: "localShell").flatMap { $0.isEmpty ? nil : $0 }
            ?? ProcessInfo.processInfo.environment["SHELL"] ?? "/bin/zsh"
        let session = TerminalSession(title: "Local", hostID: nil, kind: .local(shell: shell), model: self)
        session.startDirectory = directory
        return session
    }

    /// Opens `new` as one tab: a grid unless `layout` (whose leaves are the sessions' ids) says otherwise.
    func openTab(_ new: [TerminalSession], layout: PaneLayout? = nil, focus: Int = 0, name: String? = nil) {
        guard let layout = layout ?? PaneLayout.grid(new.map(\.id)), new.indices.contains(focus) else { return }
        var tab = TerminalTab(layout: layout, focus: new[focus].id)
        tab.name = name
        sessions += new
        tabs.append(tab)
        selection = .tab(tab.id)
        new.forEach { $0.start() }
    }

    func session(_ id: UUID) -> TerminalSession? { sessions.first { $0.id == id } }

    private func tabIndex(containing session: UUID) -> Int? {
        tabs.firstIndex { $0.layout.panes.contains(session) }
    }

    var currentTabIndex: Int? {
        guard case let .tab(id) = selection else { return nil }
        return tabs.firstIndex { $0.id == id }
    }

    func title(of tab: TerminalTab) -> String {
        tab.name ?? session(tab.focus)?.title ?? ""
    }

    /// Splits the focused pane with a fresh session to the same host (or a new local shell).
    func splitCurrent(_ axis: PaneLayout.Axis) {
        guard let t = currentTabIndex, let focused = session(tabs[t].focus),
              tabs[t].layout.panes.count < PaneLayout.maxPanes else { return NSSound.beep() }
        let new = vault.hosts.first { $0.id == focused.hostID }.map { makeSession($0) }
            ?? (focused.hostID == nil ? localSession() : TerminalSession(title: focused.title, hostID: focused.hostID, kind: focused.kind, model: self))
        sessions.append(new)
        tabs[t].layout = tabs[t].layout.splitting(focused.id, with: new.id, axis: axis)
        tabs[t].focus = new.id
        new.start()
    }

    func focus(_ session: UUID) {
        if let t = tabIndex(containing: session), tabs[t].focus != session { tabs[t].focus = session }
        self.session(session)?.hasActivity = false
    }

    /// A pane printed something: flag it unless the user is looking at it.
    func noteOutput(_ id: UUID) {
        guard let s = session(id), !s.hasActivity else { return }
        if case let .tab(tab) = selection, let t = tabs.first(where: { $0.id == tab }), t.focus == id { return }
        s.hasActivity = true
    }

    func toggleZoom() {
        guard let t = currentTabIndex, tabs[t].layout.panes.count > 1 else { return }
        tabs[t].zoomed.toggle()
    }

    func focusAdjacentPane(_ delta: Int) {
        guard let t = currentTabIndex else { return }
        let panes = tabs[t].layout.panes
        guard let i = panes.firstIndex(of: tabs[t].focus) else { return }
        tabs[t].focus = panes[(i + delta + panes.count) % panes.count]
    }

    func toggleBroadcast() {
        guard let t = currentTabIndex else { return NSSound.beep() }
        tabs[t].broadcast.toggle()
    }

    /// Every pane in the session's tab while that tab broadcasts, else `nil`.
    func broadcastTargets(of session: UUID) -> [TermView]? {
        guard let t = tabIndex(containing: session), tabs[t].broadcast else { return nil }
        return tabs[t].layout.panes.compactMap { self.session($0)?.view }
    }

    /// Closes one pane; the tab goes with its last pane.
    func close(_ id: UUID) {
        session(id)?.chat.sessionEnded()
        session(id)?.terminate()
        sessions.removeAll { $0.id == id }
        for p in prompts where p.sessionID == id { answer(p, with: nil) }
        guard let t = tabIndex(containing: id) else { return }
        let order = tabs[t].layout.panes
        if let rest = tabs[t].layout.removing(id) {
            tabs[t].layout = rest
            if tabs[t].focus == id { tabs[t].focus = rest.panes[min(order.firstIndex(of: id)!, rest.panes.count - 1)] }
            return
        }
        let closed = tabs.remove(at: t)
        if selection == .tab(closed.id) {
            selection = tabs.indices.contains(t) ? .tab(tabs[t].id) : tabs.last.map { .tab($0.id) } ?? .vault
        }
    }

    func closeTab(_ id: UUID) {
        tabs.first { $0.id == id }?.layout.panes.forEach(close)
    }

    /// ⌘W: the focused pane (and with it a one-pane tab).
    func closeCurrentTab() {
        if let t = currentTabIndex {
            close(tabs[t].focus)
        } else if sessions.isEmpty {
            NSApp.keyWindow?.performClose(nil)
        } else {
            NSSound.beep() // closing the window would kill the open sessions
        }
    }

    func renameTab(_ id: UUID, to name: String) {
        guard let t = tabs.firstIndex(where: { $0.id == id }) else { return }
        let trimmed = name.trimmingCharacters(in: .whitespaces)
        tabs[t].name = trimmed.isEmpty ? nil : trimmed
    }

    func moveTab(_ id: UUID, before target: UUID) {
        guard id != target, let from = tabs.firstIndex(where: { $0.id == id }),
              let to = tabs.firstIndex(where: { $0.id == target }) else { return }
        tabs.move(fromOffsets: [from], toOffset: to > from ? to + 1 : to)
    }

    /// The strip's order, which ⌘1…⌘9 follow.
    var tabOrder: [TabSelection] { [.vault, .sftp] + tabs.map { .tab($0.id) } }

    func selectTab(at index: Int) {
        if tabOrder.indices.contains(index) { selection = tabOrder[index] }
    }

    func selectAdjacentTab(_ delta: Int) {
        guard let i = tabOrder.firstIndex(of: selection) else { return }
        selection = tabOrder[(i + delta + tabOrder.count) % tabOrder.count]
    }

    /// ⌘+ / ⌘− / ⌘0. Font size is global, like the Settings stepper.
    func zoom(_ delta: Double?) {
        let size = UserDefaults.standard.object(forKey: "fontSize") as? Double ?? 13
        UserDefaults.standard.set(delta.map { min(max(size + $0, 9), 36) } ?? 13, forKey: "fontSize")
    }

    func showVault(focusSearch: Bool) {
        selection = .vault
        if focusSearch { searchFocusRequest += 1 }
    }

    func shutdown() {
        // ponytail: saved on quit only (each save rewrites the .bak); a crash loses the layout. Save on change if that bites.
        if loadError == nil { vault.lastSession = tabs.compactMap { workspace(of: $0, name: $0.name ?? "") } }
        saveTask?.cancel()
        if let store, loadError == nil { try? store.save(vault) }
        sessions.forEach { $0.terminate() }
        stopAllForwards()
        shutdownFiles()
        askpass?.stop()
        agent?.stop()
    }

    // MARK: Askpass broker

    func registerAuth(_ policy: AutoAnswerPolicy, session: UUID?, subject: String? = nil) -> String {
        let token = UUID().uuidString + UUID().uuidString
        auth[token] = AuthEntry(policy: policy, sessionID: session, subject: subject)
        return token
    }

    /// This binary: ssh runs it as askpass, telnet and serial sessions as their relay.
    var executable: String { Bundle.main.executablePath ?? CommandLine.arguments[0] }

    func askpassEnv(token: String) -> AskpassEnv {
        AskpassEnv(executable: executable, socket: paths.askpassSocket.path, token: token)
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
        // The owner is a terminal session, an SFTP pane or a port forward that is signing in.
        let ownerTitle: String, connection: ResolvedConnection?
        var hostID: UUID?
        if let session = sessions.first(where: { $0.id == entry.sessionID }) {
            if let t = tabIndex(containing: session.id) {
                selection = .tab(tabs[t].id)
                tabs[t].focus = session.id
            }
            ownerTitle = session.title
            hostID = session.hostID
            connection = if case let .host(c, _) = session.kind { c } else { nil }
        } else if let pane = filePanes.first(where: { $0.owner == entry.sessionID && $0.hostID != nil }) {
            selection = .sftp
            ownerTitle = "SFTP · \(pane.title)"
            hostID = pane.hostID
            connection = pane.connection
        } else if let (id, run) = forwardRuns.first(where: { $0.value.owner == entry.sessionID }) {
            let rule = vault.forwards.first { $0.id == id }
            ownerTitle = "Forward · \(rule?.displayName ?? "")"
            hostID = rule?.hostID
            connection = run.connection
        } else {
            return AskpassResponse(answer: nil)
        }
        let message = entry.subject.map { request.prompt.replacingOccurrences(of: "(stdin)", with: $0) } ?? request.prompt
        // "Save password" saves to the hop the prompt is for, not to the host at the end of the chain.
        if case let .password(user, host) = kind, let c = connection,
           let i = AutoAnswerPolicy.link(in: c.chain, user: user, host: host), i < c.jumps.count {
            hostID = c.jumps[i].hostID
        }
        let answer: String? = await withCheckedContinuation { continuation in
            prompts.append(PendingPrompt(sessionID: entry.sessionID, sessionTitle: ownerTitle, hostID: hostID,
                                         kind: kind, message: message) { continuation.resume(returning: $0) })
        }
        if answer == nil || (kind == .hostKeyConfirm && answer == "no"),
           let run = forwardRuns.values.first(where: { $0.owner == entry.sessionID }) {
            run.promptCancelled = true
        }
        return AskpassResponse(answer: answer)
    }

    func answer(_ prompt: PendingPrompt, with value: String?) {
        guard let i = prompts.firstIndex(where: { $0.id == prompt.id }) else { return }
        prompts.remove(at: i)
        prompt.reply(value)
    }
}
