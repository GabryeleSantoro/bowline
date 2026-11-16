import Foundation

/// One forwarding rule's `ssh -N` (`Launch.forward`). Watches ssh's stderr: "Authenticated to …" means the tunnel
/// is up, and the last line ssh printed says why it ended.
public final class ForwardProcess: @unchecked Sendable {
    private let process = Process()

    private init() {}

    /// `onExit` gets ssh's exit code (255 for a failed or dropped connection; `nil` if a signal killed it) and its last
    /// meaningful stderr line. ssh traps SIGTERM, so after `stop()` the code can be 255 too: callers track their own stops.
    public static func start(_ spec: LaunchSpec, onAuthenticated: @escaping @Sendable () -> Void,
                             onExit: @escaping @Sendable (_ code: Int32?, _ reason: String?) -> Void) throws -> ForwardProcess {
        let forward = ForwardProcess()
        let p = forward.process
        let errors = Pipe()
        p.executableURL = URL(filePath: spec.executable)
        p.arguments = spec.args
        p.environment = spec.environment
        p.standardInput = FileHandle.nullDevice
        p.standardOutput = FileHandle.nullDevice
        p.standardError = errors
        try p.run()
        let stderr = errors.fileHandleForReading
        Thread.detachNewThread {
            var pending = Data(), last: String?, authenticated = false
            func take(_ raw: Data) {
                let line = String(decoding: raw, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
                if !authenticated, line.hasPrefix("Authenticated to ") {
                    authenticated = true
                    onAuthenticated()
                }
                // VERBOSE ends every connection with byte counts; they never explain anything.
                if !line.isEmpty, !line.hasPrefix("Transferred:"), !line.hasPrefix("Bytes per second:") { last = line }
            }
            while case let chunk = stderr.availableData, !chunk.isEmpty {
                pending += chunk
                while let newline = pending.firstIndex(of: 10) {
                    take(pending[pending.startIndex..<newline])
                    pending = Data(pending[(newline + 1)...])
                }
            }
            if !pending.isEmpty { take(pending) }
            p.waitUntilExit()
            onExit(p.terminationReason == .exit ? p.terminationStatus : nil, last)
        }
        return forward
    }

    public func stop() {
        if process.isRunning { process.terminate() }
    }
}
