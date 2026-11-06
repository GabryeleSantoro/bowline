import AppKit
import BastionCore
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

    @ObservationIgnored let view: LocalProcessTerminalView
    @ObservationIgnored private weak var model: AppModel?
    @ObservationIgnored private var token: String?
    @ObservationIgnored private var configFile: URL?
    @ObservationIgnored private var started = false

    init(title: String, hostID: UUID?, kind: Kind, model: AppModel) {
        self.title = title
        self.hostID = hostID
        self.kind = kind
        self.model = model
        let size = UserDefaults.standard.object(forKey: "fontSize") as? Double ?? 13
        view = LocalProcessTerminalView(frame: CGRect(x: 0, y: 0, width: 800, height: 500))
        view.font = NSFont.monospacedSystemFont(ofSize: size, weight: .regular)
        view.processDelegate = self
    }

    func start() {
        guard let model else { return }
        if started { view.feed(text: "\r\n\u{1B}[2m— reconnecting —\u{1B}[0m\r\n") }
        started = true
        let base = Launch.baseEnvironment(ProcessInfo.processInfo.environment)
        let spec: LaunchSpec
        var directory: String?
        switch kind {
        case let .local(shell):
            spec = Launch.localShell(shell, base: base)
            directory = FileManager.default.homeDirectoryForCurrentUser.path
        case let .ssh(connection, alias):
            do {
                let text = try SSHConfig.render(connection, alias: alias, paths: model.paths)
                let file = model.paths.sessionsDir.appending(path: "\(id.uuidString).conf")
                guard FileManager.default.createFile(atPath: file.path, contents: Data(text.utf8),
                                                     attributes: [.posixPermissions: 0o600]) else {
                    throw CocoaError(.fileWriteUnknown)
                }
                configFile = file
            } catch {
                view.feed(text: "Cannot connect: invalid host settings (\(error)).\r\n")
                state = .exited(nil)
                return
            }
            let token = model.registerAuth(AutoAnswerPolicy(connection: connection), session: id)
            self.token = token
            let askpass = AskpassEnv(executable: Bundle.main.executablePath ?? CommandLine.arguments[0],
                                     socket: model.paths.askpassSocket.path, token: token)
            spec = Launch.ssh(configFile: configFile!, alias: alias, askpass: askpass, base: base)
        }
        state = .running
        view.startProcess(executable: spec.executable, args: spec.args, environment: spec.environmentList,
                          execName: spec.execName, currentDirectory: directory)
    }

    func terminate() {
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

extension TerminalSession: LocalProcessTerminalViewDelegate {
    func sizeChanged(source: LocalProcessTerminalView, newCols: Int, newRows: Int) {}

    func setTerminalTitle(source: LocalProcessTerminalView, title: String) {}

    func hostCurrentDirectoryUpdate(source: TerminalView, directory: String?) {}

    func processTerminated(source: TerminalView, exitCode: Int32?) {
        state = .exited(exitCode)
        cleanup()
    }
}
