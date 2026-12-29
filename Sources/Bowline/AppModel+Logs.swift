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

struct LogEntry: Identifiable, Hashable {
    var id: URL { url }
    let url: URL
    let header: SessionLogHeader
    let size: Int
    static func == (a: LogEntry, b: LogEntry) -> Bool { a.url == b.url }
    func hash(into h: inout Hasher) { h.combine(url) }
}

/// A log opened for replay.
struct LoadedLog {
    let entry: LogEntry
    let events: [SessionLogEvent]
    let truncated: Bool
    let totalBytes: Int
    var bookmarks: [LogBookmark]
}

extension AppModel {
    private var logFiles: [URL] {
        ((try? FileManager.default.contentsOfDirectory(at: paths.logsDir, includingPropertiesForKeys: nil)) ?? [])
            .filter { $0.pathExtension == "bwlog" }
    }

    func showLogs() {
        sidebar = .logs
        selection = .vault
    }

    /// Newest first. Reads only each file's first frame.
    func reloadLogs() {
        guard let logKey else { return }
        logEntries = logFiles.compactMap { url in
            guard let head = Self.readHead(of: url), let header = try? SessionLogReader.header(of: head, key: logKey) else { return nil }
            let size = (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
            return LogEntry(url: url, header: header, size: size)
        }.sorted { $0.header.started > $1.header.started }
    }

    private static func readHead(of url: URL) -> Data? {
        guard let h = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? h.close() }
        return try? h.read(upToCount: 16_384)
    }

    private func marksURL(_ url: URL) -> URL { url.appendingPathExtension("marks") }

    /// Decrypts a whole log off the main thread.
    func loadLog(_ entry: LogEntry) async -> LoadedLog? {
        guard let key = logKey else { return nil }
        let marks = marksURL(entry.url)
        return await Task.detached {
            guard let data = try? Data(contentsOf: entry.url), let r = try? SessionLogReader(data: data, key: key) else { return nil }
            let total = r.events.reduce(0) { if case let .output(d) = $1 { $0 + d.count } else { $0 } }
            let bookmarks = (try? Data(contentsOf: marks)).flatMap { try? LogBookmark.open($0, key: key) } ?? []
            return LoadedLog(entry: entry, events: r.events, truncated: r.truncated, totalBytes: total, bookmarks: bookmarks)
        }.value
    }

    func saveBookmarks(_ marks: [LogBookmark], for entry: LogEntry) {
        guard let logKey, let data = try? LogBookmark.seal(marks, key: logKey) else { return }
        let url = marksURL(entry.url)
        try? data.write(to: url, options: .atomic)
        try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
    }

    func deleteLog(_ entry: LogEntry) {
        try? FileManager.default.removeItem(at: entry.url)
        try? FileManager.default.removeItem(at: marksURL(entry.url))
        logEntries.removeAll { $0 == entry }
    }
}
