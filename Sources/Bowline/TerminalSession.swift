import AppKit
import BowlineCore
import Observation
import SwiftTerm

@MainActor @Observable
final class TerminalSession: Identifiable {
    enum Kind {
        /// A vault host, over its transport (ssh, mosh or telnet).
        case host(ResolvedConnection, alias: String)
        case serial(SerialConfig)
        case local(shell: String)
    }

    enum State: Equatable {
        case running
        case exited(Int32?)
    }

    let id = UUID()
    var title: String
    let hostID: UUID?
    let kind: Kind
    /// ssh `-v`: the debug log prints into the terminal.
    let verbose: Bool
    var state: State = .running {
        didSet { if case .exited = state { chat.sessionEnded() } }
    }
    /// When an automatic reconnect is due; `nil` when none is scheduled.
    var reconnectAt: Date?
    /// Output arrived while this pane wasn't the one being looked at (the status dot).
    var hasActivity = false
    let chat = AIChat()
    /// The AI command typed last, until it is known to be over. Here rather than on the chat's executor, so a new chat
    /// on this terminal won't type into a command an old one left running either.
    var aiRun: TerminalExecutor.Run?

    /// Where a local shell starts (a restored workspace's saved cwd); `nil` = home.
    @ObservationIgnored var startDirectory: String?
    @ObservationIgnored private var logger: SessionLogger?
    @ObservationIgnored private var osc7Directory: String?
    /// A local shell's working directory: asked of the kernel (no shell cooperation needed), else its last OSC 7 report.
    var cwd: String? {
        guard case .local = kind else { return nil }
        let pid = view.process.shellPid
        var info = proc_vnodepathinfo()
        if pid > 0, proc_pidinfo(pid, PROC_PIDVNODEPATHINFO, 0, &info, Int32(MemoryLayout<proc_vnodepathinfo>.size)) > 0 {
            let path = withUnsafePointer(to: info.pvi_cdir.vip_path) {
                $0.withMemoryRebound(to: CChar.self, capacity: Int(MAXPATHLEN)) { String(cString: $0) }
            }
            if !path.isEmpty { return path }
        }
        return osc7Directory
    }
    @ObservationIgnored let view: TermView
    @ObservationIgnored private weak var model: AppModel?
    @ObservationIgnored private var token: String?
    @ObservationIgnored private(set) var configFile: URL?
    @ObservationIgnored private var started = false
    @ObservationIgnored private var closed = false
    @ObservationIgnored private var launchedAt = Date.distantPast
    @ObservationIgnored private var retries = 0

    /// The host's own theme, if it (or its group) picked one.
    var themeName: String? { if case let .host(c, _) = kind { c.themeName } else { nil } }

    init(title: String, hostID: UUID?, kind: Kind, model: AppModel, verbose: Bool = false) {
        self.title = title
        self.hostID = hostID
        self.kind = kind
        self.verbose = verbose
        self.model = model
        view = TermView(frame: CGRect(x: 0, y: 0, width: 800, height: 500),
                        font: nil, options: TerminalOptions(scrollback: 10_000))
        let id = id
        view.processDelegate = self
        view.onData = { [weak self, weak model] bytes in
            model?.noteOutput(id)
            self?.logger?.output(bytes)
        }
        view.onFocus = { [weak model] in model?.focus(id) }
        view.inputTargets = { [weak model] in model?.broadcastTargets(of: id) }
    }

    func start() {
        guard let model else { return }
        if started { view.feed(text: "\r\n\u{1B}[2m— reconnecting —\u{1B}[0m\r\n") }
        started = true
        if logger == nil { logger = model.makeLogger(for: self) }
        reconnectAt = nil
        let base = Launch.baseEnvironment(ProcessInfo.processInfo.environment)
        switch kind {
        case let .local(shell):
            launch(Launch.localShell(shell, base: base), directory: startDirectory ?? FileManager.default.homeDirectoryForCurrentUser.path)
        case let .serial(config):
            launch(Launch.bridge(model.executable, config.arguments, base: base), directory: nil)
        case let .host(connection, _) where connection.transport == .telnet:
            guard let address = try? SSHConfig.validAddress(connection.address) else { return fail("Cannot connect: invalid address.") }
            launch(Launch.bridge(model.executable, ["--telnet", address, "\(connection.port)"], base: base), directory: nil)
        case let .host(connection, alias):
            let mosh = connection.transport == .mosh ? Launch.moshPath : nil
            if connection.transport == .mosh, mosh == nil {
                return fail("Mosh isn't installed. Install it with “brew install mosh”, or set this host to SSH.")
            }
            let file: URL
            do {
                file = try model.writeSessionConfig(connection, alias: alias, name: id.uuidString)
            } catch {
                return fail("Cannot connect: invalid host settings (\(error)).")
            }
            configFile = file
            let token = model.registerAuth(AutoAnswerPolicy(connection: connection), session: id)
            self.token = token
            let askpass = model.askpassEnv(token: token)
            let spec = mosh.map { Launch.mosh($0, configFile: file, alias: alias, askpass: askpass, base: base) }
                ?? Launch.ssh(configFile: file, alias: alias, askpass: askpass, base: base, verbose: verbose)
            let keys = connection.chain.compactMap(\.key)
            guard !keys.isEmpty else {
                launch(spec, directory: nil)
                return
            }
            // ssh only sees public keys; the private halves (the host's and its hops') must be in the agent first.
            state = .running
            view.feed(text: "\u{1B}[2m— loading \(keys.map { "“\($0.label)”" }.joined(separator: ", ")) —\u{1B}[0m\r\n")
            Task {
                do {
                    try await model.ensureKeysLoaded(for: connection, session: id)
                    if !closed { launch(spec, directory: nil) }
                } catch {
                    fail("Cannot load key: \(error)")
                    cleanup()
                }
            }
        }
    }

    private func fail(_ message: String) {
        view.feed(text: message + "\r\n")
        state = .exited(nil)
    }

    /// ssh exits 255 when the connection fails or drops; `Reconnect` decides whether and when to try again.
    private func scheduleReconnect(after code: Int32?) {
        guard code == 255, case let .host(c, _) = kind, c.transport == .ssh, !closed,
              UserDefaults.standard.object(forKey: "autoReconnect") as? Bool ?? true,
              let delay = Reconnect.delay(ranFor: Date.now.timeIntervalSince(launchedAt), retries: &retries) else { return }
        let at = Date.now.addingTimeInterval(TimeInterval(delay))
        reconnectAt = at
        Task { [weak self] in
            try? await Task.sleep(for: .seconds(delay))
            guard let self, !closed, reconnectAt == at else { return }
            start()
        }
    }

    private func launch(_ spec: LaunchSpec, directory: String?) {
        state = .running
        launchedAt = .now
        view.startProcess(executable: spec.executable, args: spec.args, environment: spec.environmentList,
                          execName: spec.execName, currentDirectory: directory)
    }

    func terminate() {
        closed = true
        logger?.close()
        if state == .running { view.terminate() }
        cleanup()
    }

    private func cleanup() {
        if let token { model?.unregisterAuth(token) }
        token = nil
        if let configFile { try? FileManager.default.removeItem(at: configFile) }
        configFile = nil
    }
}

/// SwiftTerm's view plus Bowline's hooks: broadcast, focus tracking, paste guard, context menu.
final class TermView: LocalProcessTerminalView {
    /// Every pane in this pane's tab while it broadcasts, else `nil`.
    var inputTargets: (() -> [TermView]?)?
    var onFocus: (() -> Void)?
    /// Called after each chunk of output is fed to the screen (status dots).
    var onData: ((ArraySlice<UInt8>) -> Void)?

    override func dataReceived(slice: ArraySlice<UInt8>) {
        super.dataReceived(slice: slice)
        onData?(slice)
    }
    /// What `TerminalHost` last applied, so a SwiftUI update doesn't redo it (or undo an app's DECSCUSR cursor).
    var appliedTheme: TerminalTheme?
    var appliedCursor = ""

    /// Broadcast for keys (called by the key monitor in `AppModel.init`): the other panes get the same key event, so each
    /// encodes it for its own terminal modes. SwiftTerm writes typed bytes straight to the pty, so there's no byte stream to tap.
    func mirror(_ event: NSEvent) {
        for view in inputTargets?() ?? [] where view !== self { view.keyDown(with: event) }
    }

    /// SwiftTerm sets this when the view becomes first responder (`becomeFirstResponder` itself isn't open).
    override var hasFocus: Bool {
        get { super.hasFocus }
        set {
            super.hasFocus = newValue
            if newValue { onFocus?() }
        }
    }

    /// Each pasted line may run as a command, so a long paste asks first.
    override func paste(_ sender: Any) {
        let lines = (NSPasteboard.general.string(forType: .string) ?? "").split(whereSeparator: \.isNewline).count
        if lines > 5 {
            let alert = NSAlert()
            alert.messageText = "Paste \(lines) lines?"
            alert.informativeText = "Each line may run as a command."
            alert.addButton(withTitle: "Paste")
            alert.addButton(withTitle: "Cancel")
            guard alert.runModal() == .alertFirstButtonReturn else { return }
        }
        super.paste(sender)
        for view in inputTargets?() ?? [] where view !== self { view.pasteUnguarded(sender) }
    }

    private func pasteUnguarded(_ sender: Any) { super.paste(sender) }

    override func menu(for event: NSEvent) -> NSMenu? {
        let menu = NSMenu()
        for (title, action) in [("Copy", #selector(copy(_:))), ("Paste", #selector(paste(_:))),
                                ("Select All", #selector(selectAll(_:))), ("Clear Scrollback", #selector(clearHistory)),
                                ("Find…", #selector(performTextFinderAction(_:)))] {
            let item = menu.addItem(withTitle: title, action: action, keyEquivalent: "")
            item.target = self
            item.tag = NSTextFinder.Action.showFindInterface.rawValue // read only by the Find item
        }
        menu.insertItem(.separator(), at: 3)
        return menu
    }

    @objc private func clearHistory() { clearScrollback() }

    override func validateUserInterfaceItem(_ item: NSValidatedUserInterfaceItem) -> Bool {
        item.action == #selector(clearHistory) || super.validateUserInterfaceItem(item)
    }
}

extension TerminalSession: LocalProcessTerminalViewDelegate {
    func sizeChanged(source: LocalProcessTerminalView, newCols: Int, newRows: Int) { logger?.resize(cols: newCols, rows: newRows) }

    func setTerminalTitle(source: LocalProcessTerminalView, title: String) {}

    func hostCurrentDirectoryUpdate(source: TerminalView, directory: String?) {
        // OSC 7 carries file://host/path; keep the path, and only for a local shell (remote cwd isn't restored).
        guard case .local = kind, let directory, let url = URL(string: directory), url.isFileURL else { return }
        osc7Directory = url.path
    }

    func processTerminated(source: TerminalView, exitCode: Int32?) {
        state = .exited(exitCode)
        cleanup()
        scheduleReconnect(after: exitCode)
    }
}
