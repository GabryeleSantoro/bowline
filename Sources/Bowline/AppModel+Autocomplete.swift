import AppKit
import BowlineCore
import CryptoKit
import Foundation

extension AppModel {
    var historyURL: URL { paths.support.appending(path: "history.sealed") }

    /// Missing file → empty. Corrupt file → empty, and the bad file is kept as `.corrupt` so it is never overwritten.
    func loadHistory(key: SymmetricKey) {
        guard let data = try? Data(contentsOf: historyURL) else { return }
        do {
            history = try HistoryStore.open(data, key: key)
        } catch {
            let bad = historyURL.appendingPathExtension("corrupt")
            try? FileManager.default.removeItem(at: bad)
            try? FileManager.default.moveItem(at: historyURL, to: bad)
        }
    }

    func saveHistory() {
        guard let key = logKey else { return }
        do {
            try history.seal(key: key).write(to: historyURL, options: .atomic)
            try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: historyURL.path)
        } catch {
            saveError = "Command history could not be saved: \(error)"
        }
    }

    func scope(for session: TerminalSession) -> String { session.hostID?.uuidString ?? "local" }

    /// Types the line into the focused pane and remembers it, then hands focus to the pane so a prompt's answer
    /// (`sudo`, `passwd`, `[Y/n]`) is typed there, not into the bar and its history. Beeps on the alt screen (vim, less).
    func sendFromBar(_ input: String) {
        guard let line = HistoryStore.sendable(input) else { return }
        guard let pane = focusedPane,
              pane.view.terminalContentSnapshot(region: .history(maximumScrollbackRows: 0))?.inputState.isAlternateBuffer != true
        else { return NSSound.beep() }
        history.record(line, scope: scope(for: pane))
        if line == "sudo" || line.hasPrefix("sudo ") { sudoArm.arm(pane: pane.id, at: .now) } else { sudoArm.disarm() }
        pane.view.send(txt: line + "\r")
        saveHistory()
        focusTerminal()
    }

    /// Keyboard focus to the selected tab's focused pane, after the current event (so a field being removed can't take
    /// it back). Never a hidden tab's pane: `focusedPane` is nil off a terminal tab, and nothing while the palette is up.
    func focusTerminal() {
        DispatchQueue.main.async { [self] in
            guard palette == nil, let p = focusedPane, let window = p.view.window,
                  !((window.firstResponder as? NSView)?.isDescendant(of: p.view) ?? false) // e.g. its find bar
            else { return }
            window.makeFirstResponder(p.view)
        }
    }

    /// True while a bar-sent sudo is waiting at a password prompt the pane's stored host password could answer. Reads the
    /// live screen's cursor line only; the password is not touched here.
    func sudoPromptShowing() -> Bool {
        guard sudoArm.isArmed else { return false }
        var id = focusedPane?.id
        var prompt = false
        if let pane = focusedPane, case let .host(c, _) = pane.kind, c.transport != .telnet, c.password?.isEmpty == false,
           let snap = pane.view.terminalContentSnapshot(region: .history(maximumScrollbackRows: 0)),
           let row = snap.rows.first(where: { $0.absoluteRow == snap.cursorRow }) {
            if snap.inputState.isAlternateBuffer { id = nil } else { prompt = SudoPrompt.isPrompt(row.text) }
        }
        return sudoArm.observe(pane: id, promptVisible: prompt, at: .now)
    }

    /// Types the focused host's stored password and Enter into the pane, only if the prompt is still showing. The
    /// password lives in a local for the call: not in history, state, logs or the bar.
    func fillSudoPassword() {
        guard sudoPromptShowing(), let pane = focusedPane, case let .host(c, _) = pane.kind, let password = c.password else { return }
        sudoArm.disarm()
        pane.view.send(txt: password + "\r")
    }

    /// Plain-chat client (no tools) for text-to-command; nil when AI is not configured or a required key is missing.
    var commandPromptClient: (any ChatClient)? {
        guard let s = vault.ai, !s.model.trimmingCharacters(in: .whitespaces).isEmpty else { return nil }
        if s.preset.needsKey, (s.apiKey ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return nil }
        return URLSessionChatClient(settings: s, withTools: false)
    }

    /// Only the request leaves the app. No host OS is stored, so none is sent.
    func generateCommand(_ request: String, client: any ChatClient) async throws -> String {
        try await CommandPrompt.generate(request: request, os: nil, shell: nil, client: client)
    }

    enum ShellKind { case zsh, bash }

    private static let disabledUntilKey = "autocompleteDisabledUntil"

    /// Only the expiry persists; the session flag deliberately does not.
    static func storedDisabledUntil() -> Date? {
        let t = UserDefaults.standard.double(forKey: disabledUntilKey)
        return t > 0 ? Date(timeIntervalSince1970: t) : nil
    }

    /// `nil` = until quit; a duration = until then. Re-enable with `enableAutocomplete()`.
    func disableAutocomplete(for duration: Duration?) {
        guard let duration else { gate.sessionOff = true; return }
        let c = duration.components
        let until = Date.now.addingTimeInterval(TimeInterval(c.seconds) + TimeInterval(c.attoseconds) / 1e18)
        gate.disabledUntil = until
        UserDefaults.standard.set(until.timeIntervalSince1970, forKey: Self.disabledUntilKey)
    }

    func enableAutocomplete() {
        gate = AutocompleteGate()
        UserDefaults.standard.removeObject(forKey: Self.disabledUntilKey)
    }

    func saveAsSnippet(_ command: String) { upsert(Snippet(label: "", text: command)) }

    /// Adds the file's commands to the focused pane's scope below real use (see `HistoryStore.importOld`); never counted as bar usage.
    @discardableResult
    func importShellHistory(_ url: URL, kind: ShellKind) -> Int {
        guard let pane = focusedPane, let data = try? Data(contentsOf: url) else { NSSound.beep(); return 0 }
        let scope = scope(for: pane)
        let existing = history.entries(scope: scope)
        let parsed = kind == .zsh ? HistoryImport.zsh(data) : HistoryImport.bash(data)
        history.importOld(parsed, scope: scope)
        saveHistory()
        return history.entries(scope: scope).count - existing.count
    }

    func pickAndImportHistory() {
        let panel = NSOpenPanel()
        panel.message = "Choose a zsh or bash history file"
        panel.directoryURL = FileManager.default.homeDirectoryForCurrentUser
        panel.showsHiddenFiles = true
        panel.allowsMultipleSelection = false
        guard panel.runModal() == .OK, let url = panel.url else { return }
        let kind: ShellKind
        if url.lastPathComponent.contains("zsh") { kind = .zsh }
        else if url.lastPathComponent.contains("bash") { kind = .bash }
        else {
            let a = NSAlert()
            a.messageText = "Which shell wrote this file?"
            a.addButton(withTitle: "zsh")
            a.addButton(withTitle: "bash")
            a.addButton(withTitle: "Cancel")
            switch a.runModal() {
            case .alertFirstButtonReturn: kind = .zsh
            case .alertSecondButtonReturn: kind = .bash
            default: return
            }
        }
        importShellHistory(url, kind: kind)
    }
}
