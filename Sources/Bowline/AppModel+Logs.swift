import BowlineCore
import Foundation

extension AppModel {
    /// A logger for a new session, or `nil` when logging is off, the key is missing, or the session is mosh (not logged).
    func makeLogger(for session: TerminalSession) -> SessionLogger? {
        guard UserDefaults.standard.bool(forKey: "recordLogs"), let logKey else { return nil }
        if case let .host(c, _) = session.kind, c.transport == .mosh { return nil }
        let f = DateFormatter()
        f.dateFormat = "yyyyMMdd-HHmmss"
        let stamp = f.string(from: .now)
        let url = paths.logsDir.appending(path: "\(stamp)-\(session.id.uuidString.prefix(8)).bwlog")
        let size = session.view.terminalDimensions
        return SessionLogger(url: url, key: logKey,
                             header: SessionLogHeader(title: session.title, hostID: session.hostID, cols: size.cols, rows: size.rows))
    }
}
