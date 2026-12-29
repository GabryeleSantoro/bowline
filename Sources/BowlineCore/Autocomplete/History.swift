import CryptoKit
import Foundation

public struct HistoryEntry: Codable, Equatable, Sendable {
    public var command: String
    public var lastUsed: Date
    public var count: Int
}

/// Per-scope (host UUID string or "local") command history, sealed like the vault.
public struct HistoryStore: Codable, Equatable, Sendable {
    public static let cap = 5000
    // Stored oldest-first per scope; bumped entries move to the end.
    private var byScope: [String: [HistoryEntry]] = [:]

    public init() {}

    public mutating func record(_ command: String, scope: String, now: Date = .now) {
        guard !command.hasPrefix(" ") else { return }
        var cmd = command
        while let last = cmd.last, last.isWhitespace { cmd.removeLast() }
        guard !cmd.isEmpty else { return }
        var list = byScope[scope] ?? []
        var entry = HistoryEntry(command: cmd, lastUsed: now, count: 0)
        if let i = list.firstIndex(where: { $0.command == cmd }) {
            entry.count = list[i].count
            list.remove(at: i)
        }
        entry.count += 1
        list.append(entry)
        if list.count > Self.cap { list.removeFirst(list.count - Self.cap) }
        byScope[scope] = list
    }

    /// Adds imported shell history (oldest first) below all real entries, dated by file position (1970 + index).
    /// Skips what `record` skips and what the scope already has; if the cap bites, imports are dropped, never real entries.
    public mutating func importOld(_ commands: [String], scope: String) {
        var list = byScope[scope] ?? []
        var seen = Set(list.map(\.command))
        var kept: [String] = []
        for raw in commands.reversed() where !raw.hasPrefix(" ") && kept.count < max(0, Self.cap - list.count) {
            var cmd = raw
            while let last = cmd.last, last.isWhitespace { cmd.removeLast() }
            if !cmd.isEmpty, seen.insert(cmd).inserted { kept.append(cmd) }
        }
        let old = kept.reversed().enumerated().map { HistoryEntry(command: $1, lastUsed: Date(timeIntervalSince1970: Double($0)), count: 1) }
        list.insert(contentsOf: old, at: 0)
        byScope[scope] = list
    }

    /// What the command bar types: control (Cc, incl. `\n`/`\r`/tab/ESC) and format (Cf) characters dropped, so AI or
    /// pasted text can't carry editing commands or a second line; trailing whitespace stripped, leading space kept (it
    /// keeps a line out of history). Blank → nil.
    public static func sendable(_ input: String) -> String? {
        var line = String(String.UnicodeScalarView(input.unicodeScalars.filter {
            ![.control, .format].contains($0.properties.generalCategory)
        }))
        while let last = line.last, last.isWhitespace { line.removeLast() }
        return line.isEmpty ? nil : line
    }

    public func entries(scope: String) -> [HistoryEntry] {
        Array((byScope[scope] ?? []).reversed())
    }

    public mutating func remove(_ command: String, scope: String) {
        byScope[scope]?.removeAll { $0.command == command }
    }

    public func seal(key: SymmetricKey) throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        return try ChaChaPoly.seal(encoder.encode(self), using: key).combined
    }

    public static func open(_ data: Data, key: SymmetricKey) throws -> HistoryStore {
        do {
            let plain = try ChaChaPoly.open(ChaChaPoly.SealedBox(combined: data), using: key)
            return try JSONDecoder().decode(HistoryStore.self, from: plain)
        } catch {
            throw VaultError.corrupt
        }
    }

    /// Missing file → empty. Undecryptable file → moved to `<name>.corrupt`, empty. Throws when the file exists but can't
    /// be read or moved: the caller must then not save, or it would replace real history.
    public static func load(from url: URL, key: SymmetricKey) throws -> HistoryStore {
        let data: Data
        do { data = try Data(contentsOf: url) } catch CocoaError.fileReadNoSuchFile { return HistoryStore() }
        do { return try open(data, key: key) } catch {
            let bad = url.appendingPathExtension("corrupt")
            try? FileManager.default.removeItem(at: bad)
            try FileManager.default.moveItem(at: url, to: bad)
            return HistoryStore()
        }
    }
}
