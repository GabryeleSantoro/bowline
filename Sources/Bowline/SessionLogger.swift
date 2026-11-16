import BowlineCore
import CryptoKit
import Foundation

/// Appends a session's output to its sealed log file. Bytes pile up on the main actor and go to disk from one serial
/// queue (so order holds) every second or 64 KB.
@MainActor
final class SessionLogger {
    private final class Sink: @unchecked Sendable {
        let handle: FileHandle
        let queue = DispatchQueue(label: "bowline.session-log")
        init(handle: FileHandle) { self.handle = handle }
        func write(_ data: Data) { queue.async { [handle] in try? handle.write(contentsOf: data) } }
        func close() { queue.async { [handle] in try? handle.close() } }
    }

    private var writer: SessionLogWriter
    private var buffer = Data()
    private let sink: Sink
    private var timer: Task<Void, Never>?
    private var closed = false

    init?(url: URL, key: SymmetricKey, header: SessionLogHeader) {
        let fm = FileManager.default
        guard fm.createFile(atPath: url.path, contents: nil, attributes: [.posixPermissions: 0o600]),
              let handle = try? FileHandle(forWritingTo: url) else { return nil }
        writer = SessionLogWriter(key: key, header: header)
        sink = Sink(handle: handle)
        sink.write(writer.takeNew())
    }

    func output(_ bytes: ArraySlice<UInt8>) {
        guard !closed else { return }
        buffer += bytes
        if buffer.count >= 65_536 { flush() } else if timer == nil { schedule() }
    }

    func resize(cols: Int, rows: Int) {
        guard !closed else { return }
        flushBuffer()
        writer.appendResize(cols: cols, rows: rows)
        if timer == nil { schedule() }
    }

    func close() {
        guard !closed else { return }
        flush()
        closed = true
        sink.close()
    }

    private func schedule() {
        timer = Task { [weak self] in
            try? await Task.sleep(for: .seconds(1))
            self?.flush()
        }
    }

    private func flushBuffer() {
        writer.appendOutput(buffer)
        buffer = Data()
    }

    private func flush() {
        timer?.cancel()
        timer = nil
        flushBuffer()
        sink.write(writer.takeNew())
    }
}
