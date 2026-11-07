import AppKit
import BowlineCore
import Observation
import SwiftTerm

@MainActor @Observable
final class TerminalSession: Identifiable {
    enum Kind {
        case ssh(ResolvedConnection, alias: String)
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
    var state: State = .running

    @ObservationIgnored let view: TermView
    @ObservationIgnored private weak var model: AppModel?
    @ObservationIgnored private var token: String?
    @ObservationIgnored private var configFile: URL?
    @ObservationIgnored private var started = false
    @ObservationIgnored private var closed = false

    /// The host's own theme, if it (or its group) picked one.
    var themeName: String? { if case let .ssh(c, _) = kind { c.themeName } else { nil } }

    init(title: String, hostID: UUID?, kind: Kind, model: AppModel) {
        self.title = title
        self.hostID = hostID
        self.kind = kind
        self.model = model
        view = TermView(frame: CGRect(x: 0, y: 0, width: 800, height: 500),
                        font: nil, options: TerminalOptions(scrollback: 10_000))
        view.processDelegate = self
        let id = id
        view.onFocus = { [weak model] in model?.focus(id) }
        view.inputTargets = { [weak model] in model?.broadcastTargets(of: id) }
    }

    func start() {
        guard let model else { return }
        if started { view.feed(text: "\r\n\u{1B}[2m— reconnecting —\u{1B}[0m\r\n") }
        started = true
        let base = Launch.baseEnvironment(ProcessInfo.processInfo.environment)
        switch kind {
        case let .local(shell):
            launch(Launch.localShell(shell, base: base), directory: FileManager.default.homeDirectoryForCurrentUser.path)
        case let .ssh(connection, alias):
            let file: URL
            do {
                file = try model.writeSessionConfig(connection, alias: alias, name: id.uuidString)
            } catch {
                view.feed(text: "Cannot connect: invalid host settings (\(error)).\r\n")
                state = .exited(nil)
                return
            }
            configFile = file
            let token = model.registerAuth(AutoAnswerPolicy(connection: connection), session: id)
            self.token = token
            let spec = Launch.ssh(configFile: file, alias: alias, askpass: model.askpassEnv(token: token), base: base)
            guard let key = connection.key else {
                launch(spec, directory: nil)
                return
            }
            // ssh only sees the public key; the private half has to be in the agent before it starts.
            state = .running
            view.feed(text: "\u{1B}[2m— loading key “\(key.label)” —\u{1B}[0m\r\n")
            Task {
                do {
                    try await model.ensureKeyLoaded(key, session: id)
                    if !closed { launch(spec, directory: nil) }
                } catch {
                    view.feed(text: "Cannot load key “\(key.label)”: \(error)\r\n")
                    state = .exited(nil)
                    cleanup()
                }
            }
        }
    }

    private func launch(_ spec: LaunchSpec, directory: String?) {
        state = .running
        view.startProcess(executable: spec.executable, args: spec.args, environment: spec.environmentList,
                          execName: spec.execName, currentDirectory: directory)
    }

    func terminate() {
        closed = true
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
    /// What `TerminalHost` last applied, so a SwiftUI update doesn't redo it (or undo an app's DECSCUSR cursor).
    var appliedTheme = ""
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
    func sizeChanged(source: LocalProcessTerminalView, newCols: Int, newRows: Int) {}

    func setTerminalTitle(source: LocalProcessTerminalView, title: String) {}

    func hostCurrentDirectoryUpdate(source: TerminalView, directory: String?) {}

    func processTerminated(source: TerminalView, exitCode: Int32?) {
        state = .exited(exitCode)
        cleanup()
    }
}
