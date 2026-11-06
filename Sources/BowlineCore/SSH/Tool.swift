import Foundation

public struct ToolError: Error, Equatable, CustomStringConvertible {
    public var message: String

    public init(message: String) {
        self.message = message
    }

    public var description: String { message }
}

public struct ToolResult: Sendable {
    public var status: Int32
    public var stdout: String
    public var stderr: String

    /// `self` when the tool succeeded; otherwise its stderr (or exit code) as an error.
    public func checked() throws -> ToolResult {
        guard status != 0 else { return self }
        let message = stderr.trimmingCharacters(in: .whitespacesAndNewlines)
        throw ToolError(message: message.isEmpty ? "exit \(status)" : message)
    }
}

/// Runs a short-lived command-line tool. Secrets go in through `stdin`, never `args`.
public enum Tool {
    public static func run(_ executable: String, _ args: [String], stdin: Data = Data(),
                           environment: [String: String]) async throws -> ToolResult {
        try await withCheckedThrowingContinuation { continuation in
            DispatchQueue.global().async {
                let p = Process()
                p.executableURL = URL(filePath: executable)
                p.arguments = args
                p.environment = environment
                let input = Pipe(), output = Pipe(), errors = Pipe()
                p.standardInput = input
                p.standardOutput = output
                p.standardError = errors
                // A tool that exits before reading stdin must not take the app down with SIGPIPE.
                _ = fcntl(input.fileHandleForWriting.fileDescriptor, F_SETNOSIGPIPE, 1)
                do {
                    try p.run()
                } catch {
                    continuation.resume(throwing: error)
                    return
                }
                let stderrData = Box()
                let group = DispatchGroup()
                DispatchQueue.global().async(group: group) {
                    stderrData.value = errors.fileHandleForReading.readDataToEndOfFile()
                }
                try? input.fileHandleForWriting.write(contentsOf: stdin)
                try? input.fileHandleForWriting.close()
                let out = output.fileHandleForReading.readDataToEndOfFile()
                group.wait()
                p.waitUntilExit()
                continuation.resume(returning: ToolResult(status: p.terminationStatus,
                                                          stdout: String(decoding: out, as: UTF8.self),
                                                          stderr: String(decoding: stderrData.value, as: UTF8.self)))
            }
        }
    }

    private final class Box: @unchecked Sendable {
        var value = Data()
    }
}
