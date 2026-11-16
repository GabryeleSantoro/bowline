import Foundation
import Synchronization

public struct SFTPError: Error, Equatable, CustomStringConvertible {
    public var code: UInt32
    public var message: String

    public init(code: UInt32, message: String) {
        self.code = code
        self.message = message
    }

    public static let eof: UInt32 = 1
    public static let noSuchFile: UInt32 = 2
    public static let permissionDenied: UInt32 = 3
    static let badMessage = SFTPError(code: 5, message: "The SFTP server sent a malformed reply.")

    public var description: String {
        if !message.isEmpty { return message }
        return switch code {
        case Self.noSuchFile: "No such file or folder"
        case Self.permissionDenied: "Permission denied"
        default: "SFTP error \(code)"
        }
    }
}

/// What Bowline reads from SFTP v3 ATTRS (and from `lstat` for local files).
public struct FileAttributes: Hashable, Sendable {
    public var size: Int64
    /// `st_mode`: type bits plus permissions. 0 when the server didn't say.
    public var mode: UInt32
    public var modified: Date?

    public init(size: Int64 = 0, mode: UInt32 = 0, modified: Date? = nil) {
        self.size = size
        self.mode = mode
        self.modified = modified
    }

    public var isDirectory: Bool { mode & 0o170000 == 0o040000 }
    public var isSymlink: Bool { mode & 0o170000 == 0o120000 }
    public var permissions: UInt32 { mode & 0o7777 }

    /// `drwxr-xr-x`, as `ls -l` prints it.
    public var modeString: String {
        let type: Character = isDirectory ? "d" : isSymlink ? "l" : "-"
        let bits = (0..<9).map { i -> Character in
            mode & (0o400 >> UInt32(i)) == 0 ? "-" : Array("rwx")[i % 3]
        }
        return String([type] + bits)
    }
}

public struct FileEntry: Hashable, Identifiable, Sendable {
    public var name: String
    public var attributes: FileAttributes
    public var id: String { name }

    public init(name: String, attributes: FileAttributes) {
        self.name = name
        self.attributes = attributes
    }
}

/// An SFTP v3 client speaking over a child's stdin/stdout: `ssh … -s <alias> sftp`, or `sftp-server` itself in tests.
/// Requests are pipelined: each gets an id, a reader thread matches replies to waiters, and writes go through one
/// serial queue so a slow server never blocks the reader (or the caller).
/// ponytail: names are decoded as UTF-8, so a non-UTF-8 remote name can be listed but not opened; keep raw bytes if that bites.
public final class SFTPClient: @unchecked Sendable {
    struct Packet {
        var type: UInt8
        var body: Reader

        /// Moves past a reply of type `expected`, or throws the server's status (or a malformed-reply error).
        mutating func expect(_ expected: UInt8) throws {
            if type == expected, expected != T.status { return }
            guard type == T.status else { throw SFTPError.badMessage }
            let code = try body.u32()
            if code == 0, expected == T.status { return }
            throw SFTPError(code: code, message: (try? body.string()) ?? "")
        }
    }

    /// Packet types (draft-ietf-secsh-filexfer-02).
    enum T {
        static let initialize: UInt8 = 1, version: UInt8 = 2, open: UInt8 = 3, close: UInt8 = 4, read: UInt8 = 5,
                   write: UInt8 = 6, lstat: UInt8 = 7, setstat: UInt8 = 9, opendir: UInt8 = 11, readdir: UInt8 = 12,
                   remove: UInt8 = 13, mkdir: UInt8 = 14, rmdir: UInt8 = 15, realpath: UInt8 = 16, stat: UInt8 = 17,
                   rename: UInt8 = 18, status: UInt8 = 101, handle: UInt8 = 102, data: UInt8 = 103, name: UInt8 = 104,
                   attrs: UInt8 = 105
    }

    private struct State {
        var nextID: UInt32 = 0
        var waiting: [UInt32: CheckedContinuation<Packet, Error>] = [:]
        var failure: Error?
    }

    /// Bigger replies than this mean a broken or hostile server (ours ask for 32 KB at a time).
    static let maxPacket = 1 << 20
    private let process = Process()
    private let input: FileHandle
    private let output: FileHandle
    private let errors: FileHandle
    private let writes = DispatchQueue(label: "app.bowline.sftp.write")
    private let state = Mutex(State())

    private init(_ executable: String, _ arguments: [String], environment: [String: String]) throws {
        let stdin = Pipe(), stdout = Pipe(), stderr = Pipe()
        process.executableURL = URL(filePath: executable)
        process.arguments = arguments
        process.environment = environment
        process.standardInput = stdin
        process.standardOutput = stdout
        process.standardError = stderr
        input = stdin.fileHandleForWriting
        output = stdout.fileHandleForReading
        errors = stderr.fileHandleForReading
        _ = fcntl(input.fileDescriptor, F_SETNOSIGPIPE, 1)
        try process.run()
    }

    /// Starts the child and completes the version handshake. With ssh this is when sign-in (and any prompt) happens.
    public static func start(_ executable: String, _ arguments: [String], environment: [String: String]) async throws -> SFTPClient {
        let client = try SFTPClient(executable, arguments, environment: environment)
        var reply: Packet = try await withCheckedThrowingContinuation { c in
            // VERSION carries no request id; 0 is never handed out. The reader starts only once this waiter is in place,
            // so a child that dies at once (a refused sign-in) still fails it.
            client.state.withLock { $0.waiting[0] = c }
            Thread.detachNewThread { client.readLoop() }
            var w = Writer()
            w.u32(5)
            w.u8(T.initialize)
            w.u32(3)
            client.send(w.data)
        }
        guard reply.type == T.version, try reply.body.u32() >= 3 else {
            client.close()
            throw SFTPError.badMessage
        }
        return client
    }

    /// Ends the child; outstanding requests fail.
    public func close() {
        if process.isRunning { process.terminate() }
    }

    // MARK: Transport

    private func send(_ packet: Data) {
        writes.async { [self] in
            do { try input.write(contentsOf: packet) } catch { fail(error) }
        }
    }

    func request(_ type: UInt8, _ fill: (inout Writer) -> Void) async throws -> Packet {
        var body = Writer()
        fill(&body)
        return try await withCheckedThrowingContinuation { c in
            let id: UInt32? = state.withLock { s in
                guard s.failure == nil else { return nil }
                s.nextID = s.nextID == UInt32.max ? 1 : s.nextID + 1
                s.waiting[s.nextID] = c
                return s.nextID
            }
            guard let id else { return c.resume(throwing: state.withLock { $0.failure! }) }
            var w = Writer()
            w.u32(UInt32(body.data.count + 5))
            w.u8(type)
            w.u32(id)
            w.data.append(body.data)
            send(w.data)
        }
    }

    private func readLoop() {
        let fd = output.fileDescriptor
        while let header = Self.read(fd, 4) {
            let length = Int(header.reduce(UInt32(0)) { $0 << 8 | UInt32($1) })
            guard (1...Self.maxPacket).contains(length), let packet = Self.read(fd, length) else { break }
            var reader = Reader(packet)
            guard let type = try? reader.u8() else { break }
            let id = type == T.version ? 0 : try? reader.u32()
            guard let id else { break }
            let waiter = state.withLock { $0.waiting.removeValue(forKey: id) }
            waiter?.resume(returning: Packet(type: type, body: reader))
        }
        process.waitUntilExit()
        let stderr = String(decoding: errors.readDataToEndOfFile(), as: UTF8.self)
            .split(whereSeparator: \.isNewline).last.map(String.init)
        fail(SFTPError(code: 7, message: stderr ?? "The SFTP connection closed."))
    }

    private func fail(_ error: Error) {
        let waiters = state.withLock { s in
            if s.failure == nil { s.failure = error }
            defer { s.waiting = [:] }
            return Array(s.waiting.values)
        }
        for w in waiters { w.resume(throwing: error) }
    }

    /// Exactly `count` bytes, or `nil` at EOF.
    private static func read(_ fd: Int32, _ count: Int) -> Data? {
        var data = Data(count: count)
        var got = 0
        while got < count {
            let n = data.withUnsafeMutableBytes { Darwin.read(fd, $0.baseAddress! + got, count - got) }
            if n < 0, errno == EINTR { continue }
            guard n > 0 else { return nil }
            got += n
        }
        return data
    }

    // MARK: Operations

    public func realpath(_ path: String) async throws -> String {
        var p = try await request(T.realpath) { $0.string(path) }
        try p.expect(T.name)
        guard try p.body.u32() >= 1 else { throw SFTPError.badMessage }
        return try p.body.string()
    }

    /// Follows symlinks.
    public func stat(_ path: String) async throws -> FileAttributes {
        try await attrs(T.stat, path)
    }

    /// Doesn't follow symlinks.
    public func lstat(_ path: String) async throws -> FileAttributes {
        try await attrs(T.lstat, path)
    }

    private func attrs(_ type: UInt8, _ path: String) async throws -> FileAttributes {
        var p = try await request(type) { $0.string(path) }
        try p.expect(T.attrs)
        return try p.body.attrs()
    }

    /// The folder's entries without `.` and `..`, with `lstat` attributes (a symlink shows as a symlink).
    public func list(_ path: String) async throws -> [FileEntry] {
        let handle = try await handle(T.opendir) { $0.string(path) }
        var entries: [FileEntry] = []
        do {
            while true {
                var p = try await request(T.readdir) { $0.bytes(handle) }
                do { try p.expect(T.name) } catch let e as SFTPError where e.code == SFTPError.eof { break }
                for _ in 0..<(try p.body.u32()) {
                    let name = try p.body.string()
                    _ = try p.body.bytes() // longname, for humans
                    let attributes = try p.body.attrs()
                    if RemotePath.isSafeName(name) { entries.append(FileEntry(name: name, attributes: attributes)) }
                }
            }
        } catch {
            try? await closeHandle(handle)
            throw error
        }
        try await closeHandle(handle)
        return entries
    }

    public func mkdir(_ path: String) async throws {
        try await status(T.mkdir) { $0.string(path); $0.u32(0) }
    }

    public func rmdir(_ path: String) async throws {
        try await status(T.rmdir) { $0.string(path) }
    }

    public func remove(_ path: String) async throws {
        try await status(T.remove) { $0.string(path) }
    }

    /// Fails when `to` exists (SFTP v3 semantics).
    public func rename(_ from: String, to: String) async throws {
        try await status(T.rename) { $0.string(from); $0.string(to) }
    }

    public func chmod(_ path: String, mode: UInt32) async throws {
        try await status(T.setstat) { $0.string(path); $0.u32(Attr.permissions); $0.u32(mode & 0o7777) }
    }

    /// `write` creates or truncates the file, with `mode` for a new one.
    public func openHandle(_ path: String, write: Bool, mode: UInt32 = 0o644) async throws -> Data {
        try await handle(T.open) { w in
            w.string(path)
            w.u32(write ? 0x02 | 0x08 | 0x10 : 0x01) // WRITE|CREAT|TRUNC : READ
            if write { w.u32(Attr.permissions); w.u32(mode & 0o7777) } else { w.u32(0) }
        }
    }

    /// Up to `count` bytes at `offset`; `nil` at end of file. The server may return fewer bytes than asked.
    public func read(_ handle: Data, at offset: Int64, count: Int) async throws -> Data? {
        var p = try await request(T.read) { $0.bytes(handle); $0.u64(UInt64(offset)); $0.u32(UInt32(count)) }
        do { try p.expect(T.data) } catch let e as SFTPError where e.code == SFTPError.eof { return nil }
        return try p.body.bytes()
    }

    public func write(_ handle: Data, at offset: Int64, _ data: Data) async throws {
        try await status(T.write) { $0.bytes(handle); $0.u64(UInt64(offset)); $0.bytes(data) }
    }

    public func closeHandle(_ handle: Data) async throws {
        try await status(T.close) { $0.bytes(handle) }
    }

    private func handle(_ type: UInt8, _ fill: (inout Writer) -> Void) async throws -> Data {
        var p = try await request(type, fill)
        try p.expect(T.handle)
        return try p.body.bytes()
    }

    private func status(_ type: UInt8, _ fill: (inout Writer) -> Void) async throws {
        var p = try await request(type, fill)
        try p.expect(T.status)
    }
}

enum Attr {
    static let size: UInt32 = 0x1, uidgid: UInt32 = 0x2, permissions: UInt32 = 0x4, times: UInt32 = 0x8, extended: UInt32 = 0x8000_0000
}

struct Writer {
    var data = Data()

    mutating func u8(_ v: UInt8) { data.append(v) }
    mutating func u32(_ v: UInt32) { withUnsafeBytes(of: v.bigEndian) { data.append(contentsOf: $0) } }
    mutating func u64(_ v: UInt64) { withUnsafeBytes(of: v.bigEndian) { data.append(contentsOf: $0) } }
    mutating func bytes(_ d: Data) { u32(UInt32(d.count)); data.append(d) }
    mutating func string(_ s: String) { bytes(Data(s.utf8)) }
}

/// Bounds-checked reads over a reply. Every length comes from the server, so nothing is trusted.
struct Reader {
    private let data: Data
    private var position = 0

    init(_ data: Data) {
        self.data = Data(data) // zero-based indices
    }

    private mutating func take(_ n: Int) throws -> Data {
        guard n >= 0, n <= data.count - position else { throw SFTPError.badMessage }
        defer { position += n }
        return data.subdata(in: position..<position + n)
    }

    mutating func u8() throws -> UInt8 { try take(1)[0] }
    mutating func u32() throws -> UInt32 { try take(4).reduce(0) { $0 << 8 | UInt32($1) } }
    mutating func u64() throws -> UInt64 { try take(8).reduce(0) { $0 << 8 | UInt64($1) } }
    mutating func bytes() throws -> Data { try take(Int(try u32())) }
    mutating func string() throws -> String { String(decoding: try bytes(), as: UTF8.self) }

    mutating func attrs() throws -> FileAttributes {
        let flags = try u32()
        var a = FileAttributes()
        if flags & Attr.size != 0 { a.size = Int64(clamping: try u64()) }
        if flags & Attr.uidgid != 0 { _ = try take(8) }
        if flags & Attr.permissions != 0 { a.mode = try u32() }
        if flags & Attr.times != 0 {
            _ = try u32() // atime
            a.modified = Date(timeIntervalSince1970: TimeInterval(try u32()))
        }
        if flags & Attr.extended != 0 {
            for _ in 0..<(try u32()) { _ = try bytes(); _ = try bytes() }
        }
        return a
    }
}
