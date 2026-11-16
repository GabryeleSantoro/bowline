import Foundation

/// A file system a browser pane shows and a transfer copies between: this Mac, or a host over SFTP.
public protocol FileVolume: Sendable {
    func home() async throws -> String
    func list(_ path: String) async throws -> [FileEntry]
    /// Follows symlinks.
    func stat(_ path: String) async throws -> FileAttributes
    func mkdir(_ path: String) async throws
    /// Fails when `to` exists.
    func rename(_ from: String, to: String) async throws
    func chmod(_ path: String, mode: UInt32) async throws
    /// Permanently; a folder goes with everything in it.
    func delete(_ path: String, isDirectory: Bool) async throws
    /// `write` creates or truncates, with `mode` for a new file.
    func open(_ path: String, write: Bool, mode: UInt32) async throws -> any OpenFile
}

public protocol OpenFile: Sendable {
    /// Up to `count` bytes at `offset`, `nil` at end of file.
    func read(at offset: Int64, count: Int) async throws -> Data?
    func write(at offset: Int64, _ data: Data) async throws
    func close() async throws
}

public enum RemotePath {
    public static func join(_ dir: String, _ name: String) -> String {
        name.isEmpty ? dir : dir.isEmpty ? name : dir.hasSuffix("/") ? dir + name : dir + "/" + name
    }

    public static func parent(_ path: String) -> String {
        (path as NSString).deletingLastPathComponent.isEmpty ? "/" : (path as NSString).deletingLastPathComponent
    }

    /// A listed name the server could use to escape the folder (`..`, `a/../../x`, a NUL that truncates) is dropped:
    /// downloading a folder joins these names onto a local path.
    public static func isSafeName(_ name: String) -> Bool {
        !name.isEmpty && name != "." && name != ".." && !name.contains("/") && !name.contains("\0")
    }

    /// "Keep Both": `report.pdf` → `report (1).pdf`, `.bashrc` → `.bashrc (1)`.
    public static func uniqueName(_ name: String, taken: Set<String>) -> String {
        guard taken.contains(name) else { return name }
        let ext = (name as NSString).pathExtension, base = (name as NSString).deletingPathExtension
        for i in 1... {
            let candidate = ext.isEmpty || base.isEmpty ? "\(name) (\(i))" : "\(base) (\(i)).\(ext)"
            if !taken.contains(candidate) { return candidate }
        }
        fatalError("unreachable")
    }
}

// MARK: Remote

extension SFTPClient: FileVolume {
    public func home() async throws -> String { try await realpath(".") }

    public func delete(_ path: String, isDirectory: Bool) async throws {
        guard isDirectory else { return try await remove(path) }
        for e in try await list(path) {
            try await delete(RemotePath.join(path, e.name), isDirectory: e.attributes.isDirectory) // a symlink is removed, not followed
        }
        try await rmdir(path)
    }

    public func open(_ path: String, write: Bool, mode: UInt32) async throws -> any OpenFile {
        RemoteFile(client: self, handle: try await openHandle(path, write: write, mode: mode))
    }
}

struct RemoteFile: OpenFile {
    let client: SFTPClient
    let handle: Data

    func read(at offset: Int64, count: Int) async throws -> Data? { try await client.read(handle, at: offset, count: count) }
    func write(at offset: Int64, _ data: Data) async throws { try await client.write(handle, at: offset, data) }
    func close() async throws { try await client.closeHandle(handle) }
}

// MARK: Local

public struct LocalVolume: FileVolume {
    public init() {}

    public func home() async throws -> String { FileManager.default.homeDirectoryForCurrentUser.path }

    public func list(_ path: String) async throws -> [FileEntry] {
        try FileManager.default.contentsOfDirectory(atPath: path).compactMap { name in
            (try? Self.attributes(RemotePath.join(path, name), follow: false)).map { FileEntry(name: name, attributes: $0) }
        }
    }

    public func stat(_ path: String) async throws -> FileAttributes { try Self.attributes(path, follow: true) }

    public func mkdir(_ path: String) async throws {
        try FileManager.default.createDirectory(atPath: path, withIntermediateDirectories: false)
    }

    public func rename(_ from: String, to: String) async throws {
        try FileManager.default.moveItem(atPath: from, toPath: to)
    }

    public func chmod(_ path: String, mode: UInt32) async throws {
        guard Darwin.chmod(path, mode_t(mode & 0o7777)) == 0 else { throw Self.posixError() }
    }

    public func delete(_ path: String, isDirectory: Bool) async throws {
        try FileManager.default.removeItem(atPath: path)
    }

    /// What the browser does instead of `delete` on this Mac.
    public func trash(_ path: String) throws {
        try FileManager.default.trashItem(at: URL(filePath: path), resultingItemURL: nil)
    }

    public func open(_ path: String, write: Bool, mode: UInt32) async throws -> any OpenFile {
        let fd = write ? Darwin.open(path, O_WRONLY | O_CREAT | O_TRUNC, mode_t(mode & 0o7777)) : Darwin.open(path, O_RDONLY)
        guard fd >= 0 else { throw Self.posixError() }
        return LocalFile(fd: fd)
    }

    static func attributes(_ path: String, follow: Bool) throws -> FileAttributes {
        var st = Darwin.stat()
        guard fstatat(AT_FDCWD, path, &st, follow ? 0 : AT_SYMLINK_NOFOLLOW) == 0 else { throw posixError() }
        return FileAttributes(size: Int64(st.st_size), mode: UInt32(st.st_mode),
                              modified: Date(timeIntervalSince1970: TimeInterval(st.st_mtimespec.tv_sec)))
    }

    static func posixError() -> Error { POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
}

struct LocalFile: OpenFile {
    let fd: Int32

    func read(at offset: Int64, count: Int) async throws -> Data? {
        var data = Data(count: count)
        let n = data.withUnsafeMutableBytes { pread(fd, $0.baseAddress, count, off_t(offset)) }
        guard n >= 0 else { throw LocalVolume.posixError() }
        return n == 0 ? nil : data.prefix(n)
    }

    func write(at offset: Int64, _ data: Data) async throws {
        var done = 0
        while done < data.count {
            let n = data.withUnsafeBytes { pwrite(fd, $0.baseAddress! + done, data.count - done, off_t(offset) + off_t(done)) }
            guard n > 0 else { throw LocalVolume.posixError() }
            done += n
        }
    }

    func close() async throws { Darwin.close(fd) }
}

// MARK: Transfers

public struct TransferItem: Equatable, Sendable {
    /// Relative to the item being copied; `""` is the item itself.
    public var path: String
    public var isDirectory: Bool
    public var size: Int64
    public var mode: UInt32
}

public enum Transfer {
    public static let chunk = 32 * 1024
    /// Chunks in flight per file, so a long round trip doesn't cap throughput at chunk / RTT.
    public static let window = 32

    /// The item and, for a folder, everything under it (folders before their contents).
    /// ponytail: symlinks inside a folder are skipped (following them could loop); a selected symlink is followed.
    public static func plan(_ volume: any FileVolume, _ path: String) async throws -> [TransferItem] {
        let root = try await volume.stat(path)
        var items = [TransferItem(path: "", isDirectory: root.isDirectory, size: root.isDirectory ? 0 : root.size, mode: root.permissions)]
        guard root.isDirectory else { return items }
        var pending = [""]
        while let dir = pending.popLast() {
            for e in try await volume.list(RemotePath.join(path, dir)) where !e.attributes.isSymlink {
                let rel = RemotePath.join(dir, e.name)
                let a = e.attributes
                items.append(TransferItem(path: rel, isDirectory: a.isDirectory, size: a.isDirectory ? 0 : a.size, mode: a.permissions))
                if a.isDirectory { pending.append(rel) }
            }
        }
        return items.sorted { $0.path < $1.path } // a folder sorts before anything inside it
    }

    /// Copies a plan to `destination` (the new path of the item itself). Existing files are overwritten and
    /// existing folders merged. `progress` gets each chunk's byte count. Cancellable; a cancelled file is removed.
    public static func run(_ items: [TransferItem], from source: any FileVolume, _ sourcePath: String,
                           to target: any FileVolume, _ destination: String,
                           progress: @escaping @Sendable (Int) -> Void) async throws {
        for item in items {
            try Task.checkCancellation()
            let to = RemotePath.join(destination, item.path)
            if item.isDirectory {
                try? await target.mkdir(to) // already there = merge; anything worse shows up on the first file
            } else {
                try await copyFile(source, RemotePath.join(sourcePath, item.path), target, to, item, progress)
            }
        }
    }

    private static func copyFile(_ source: any FileVolume, _ from: String, _ target: any FileVolume, _ to: String,
                                 _ item: TransferItem, _ progress: @escaping @Sendable (Int) -> Void) async throws {
        let input = try await source.open(from, write: false, mode: 0)
        let output: any OpenFile
        do { output = try await target.open(to, write: true, mode: item.mode == 0 ? 0o644 : item.mode) } catch {
            try? await input.close()
            throw error
        }
        do {
            try await withThrowingTaskGroup(of: Int.self) { group in
                var offset: Int64 = 0, inFlight = 0
                while true {
                    while inFlight < window, offset < item.size {
                        let at = offset, count = Int(min(Int64(chunk), item.size - offset))
                        group.addTask { try await copyRange(input, output, at, count) }
                        offset += Int64(count)
                        inFlight += 1
                    }
                    guard let n = try await group.next() else { break }
                    inFlight -= 1
                    progress(n)
                }
            }
            // Whatever lies past the listed size: a file that grew, or one that reports 0 (Linux /proc).
            var at = item.size
            while let data = try await input.read(at: at, count: chunk), !data.isEmpty {
                try Task.checkCancellation()
                try await output.write(at: at, data)
                at += Int64(data.count)
                progress(data.count)
            }
            try await output.close()
            try await input.close()
        } catch {
            try? await output.close()
            try? await input.close()
            try? await target.delete(to, isDirectory: false)
            throw error
        }
    }

    /// One chunk, re-reading after a short read.
    private static func copyRange(_ input: any OpenFile, _ output: any OpenFile, _ start: Int64, _ count: Int) async throws -> Int {
        var at = start, left = count
        while left > 0 {
            try Task.checkCancellation()
            guard let data = try await input.read(at: at, count: left), !data.isEmpty else { break } // file shrank
            try await output.write(at: at, data)
            at += Int64(data.count)
            left -= data.count
        }
        return count - left
    }
}
