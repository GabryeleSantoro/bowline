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

    /// Types the line into the focused pane and remembers it.
    func sendFromBar(_ input: String) {
        guard let line = HistoryStore.sendable(input) else { return }
        guard let pane = focusedPane else { return NSSound.beep() }
        history.record(line, scope: scope(for: pane))
        pane.view.send(txt: line + "\r")
        saveHistory()
    }
}
