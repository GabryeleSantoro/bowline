import CryptoKit
import Foundation

public enum SessionLogError: Error, Equatable {
    case notALog, corrupt
}

public struct SessionLogHeader: Codable, Equatable, Sendable {
    public var title: String
    public var hostID: UUID?
    public var cols: Int
    public var rows: Int
    public var started: Date

    public init(title: String, hostID: UUID? = nil, cols: Int, rows: Int, started: Date = .now) {
        self.title = title
        self.hostID = hostID
        self.cols = cols
        self.rows = rows
        self.started = started
    }
}

public enum SessionLogEvent: Equatable, Sendable {
    case output(Data)
    case resize(cols: Int, rows: Int)
}

/// File layout: magic `BWLG1`, then frames of `UInt32 big-endian length` + ChaChaPoly combined box.
/// Frame 0 is the JSON header; later frames are a tag byte (`o` output / `r` resize + two UInt16) then payload.
/// Each frame is sealed on its own, so a crash mid-write loses at most the last frame and appending needs no rewrite.
enum LogFormat {
    static let magic = Data("BWLG1".utf8)

    static func frame(_ plain: Data, key: SymmetricKey) -> Data {
        // seal only throws for a bad nonce or key size; neither is possible here.
        let box = try! ChaChaPoly.seal(plain, using: key).combined
        var n = UInt32(box.count).bigEndian
        return Data(bytes: &n, count: 4) + box
    }
}

/// Builds a log; the app appends `takeNew()` to the file as it goes, so nothing is kept after it's taken.
public struct SessionLogWriter: Sendable {
    private let key: SymmetricKey
    private var pending: Data

    public init(key: SymmetricKey, header: SessionLogHeader) {
        self.key = key
        let enc = JSONEncoder()
        enc.dateEncodingStrategy = .secondsSince1970
        pending = LogFormat.magic + LogFormat.frame(try! enc.encode(header), key: key)
    }

    public mutating func appendOutput(_ bytes: Data) {
        guard !bytes.isEmpty else { return }
        pending += LogFormat.frame(Data("o".utf8) + bytes, key: key)
    }

    public mutating func appendResize(cols: Int, rows: Int) {
        var c = UInt16(clamping: cols).bigEndian, r = UInt16(clamping: rows).bigEndian
        pending += LogFormat.frame(Data("r".utf8) + Data(bytes: &c, count: 2) + Data(bytes: &r, count: 2), key: key)
    }

    /// Bytes added since the last call.
    public mutating func takeNew() -> Data {
        defer { pending = Data() }
        return pending
    }
}

/// A note pinned to a point in a log: the number of output bytes replayed when it was made.
public struct LogBookmark: Codable, Equatable, Identifiable, Sendable {
    public var id: UUID
    public var offset: Int
    public var note: String
    public init(id: UUID = UUID(), offset: Int, note: String) {
        self.id = id
        self.offset = offset
        self.note = note
    }

    public static func seal(_ marks: [LogBookmark], key: SymmetricKey) throws -> Data {
        try ChaChaPoly.seal(JSONEncoder().encode(marks), using: key).combined
    }

    public static func open(_ data: Data, key: SymmetricKey) throws -> [LogBookmark] {
        do {
            return try JSONDecoder().decode([LogBookmark].self, from: ChaChaPoly.open(ChaChaPoly.SealedBox(combined: data), using: key))
        } catch {
            throw SessionLogError.corrupt
        }
    }
}

public struct SessionLogReader: Sendable {
    public let header: SessionLogHeader
    public let events: [SessionLogEvent]
    /// The file ended inside a frame (a crash or a copy in progress); everything before it was read.
    public let truncated: Bool

    /// Just the header, without opening the rest (for lists).
    public static func header(of data: Data, key: SymmetricKey) throws -> SessionLogHeader {
        guard data.starts(with: LogFormat.magic) else { throw SessionLogError.notALog }
        let start = data.startIndex + LogFormat.magic.count
        guard data.endIndex - start >= 4 else { throw SessionLogError.notALog }
        let n = data[start..<start + 4].reduce(0) { $0 << 8 | Int($1) }
        guard data.endIndex - start - 4 >= n else { throw SessionLogError.notALog }
        guard let plain = try? ChaChaPoly.open(ChaChaPoly.SealedBox(combined: data[start + 4..<start + 4 + n]), using: key) else { throw SessionLogError.corrupt }
        let dec = JSONDecoder()
        dec.dateDecodingStrategy = .secondsSince1970
        guard let h = try? dec.decode(SessionLogHeader.self, from: plain) else { throw SessionLogError.corrupt }
        return h
    }

    public init(data: Data, key: SymmetricKey) throws {
        guard data.starts(with: LogFormat.magic) else { throw SessionLogError.notALog }
        var pos = data.startIndex + LogFormat.magic.count
        var frames: [Data] = []
        var cut = false
        while pos < data.endIndex {
            guard data.endIndex - pos >= 4 else { cut = true; break }
            let n = data[pos..<pos + 4].reduce(0) { $0 << 8 | Int($1) }
            pos += 4
            guard data.endIndex - pos >= n else { cut = true; break }
            do {
                frames.append(try ChaChaPoly.open(ChaChaPoly.SealedBox(combined: data[pos..<pos + n]), using: key))
            } catch {
                throw SessionLogError.corrupt
            }
            pos += n
        }
        guard let first = frames.first else { throw SessionLogError.notALog }
        let dec = JSONDecoder()
        dec.dateDecodingStrategy = .secondsSince1970
        guard let h = try? dec.decode(SessionLogHeader.self, from: first) else { throw SessionLogError.corrupt }
        header = h
        truncated = cut
        events = try frames.dropFirst().map { f in
            let body = f.dropFirst()
            switch f.first {
            case UInt8(ascii: "o"): return .output(Data(body))
            case UInt8(ascii: "r") where body.count == 4:
                let b = Array(body)
                return .resize(cols: Int(b[0]) << 8 | Int(b[1]), rows: Int(b[2]) << 8 | Int(b[3]))
            default: throw SessionLogError.corrupt
            }
        }
    }
}
