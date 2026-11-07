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

    @ObservationIgnored let view: LocalProcessTerminalView
    @ObservationIgnored private weak var model: AppModel?
    @ObservationIgnored private var token: String?
    @ObservationIgnored private var configFile: URL?
    @ObservationIgnored private var started = false
    @ObservationIgnored private var closed = false

    init(title: String, hostID: UUID?, kind: Kind, model: AppModel) {
        self.title = title
        self.hostID = hostID
        self.kind = kind
        self.model = model
        let size = UserDefaults.standard.object(forKey: "fontSize") as? Double ?? 13
        view = LocalProcessTerminalView(frame: CGRect(x: 0, y: 0, width: 800, height: 500))
        view.font = NSFont.monospacedSystemFont(ofSize: size, weight: .regular)
        TerminalTheme.apply(to: view)
        view.processDelegate = self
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

/// Default palette until per-host themes land (M3): graphite background, softened ANSI colours.
enum TerminalTheme {
    static let background = NSColor(hex: 0x15171C)
    private static let ansi: [UInt32] = [
        0x1E2128, 0xD9706B, 0x8FBF7F, 0xE2B866, 0x6FA3D9, 0xB48ED6, 0x67B8B0, 0xC5CAD3,
        0x5A6170, 0xEB8580, 0xA6D394, 0xEFCB84, 0x8DB8E6, 0xC9A6E4, 0x86CEC6, 0xEEF0F4,
    ]

    @MainActor static func apply(to view: LocalProcessTerminalView) {
        view.nativeBackgroundColor = background
        view.nativeForegroundColor = NSColor(hex: 0xD6DAE1)
        view.caretColor = NSColor(hex: 0xE8B04B)
        view.selectedTextBackgroundColor = NSColor(hex: 0x34405A)
        view.installColors(ansi.map { SwiftTerm.Color(red8: UInt16($0 >> 16 & 0xFF), green8: UInt16($0 >> 8 & 0xFF), blue8: UInt16($0 & 0xFF)) })
    }
}

extension NSColor {
    convenience init(hex: UInt32) {
        self.init(srgbRed: CGFloat(hex >> 16 & 0xFF) / 255, green: CGFloat(hex >> 8 & 0xFF) / 255,
                  blue: CGFloat(hex & 0xFF) / 255, alpha: 1)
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
