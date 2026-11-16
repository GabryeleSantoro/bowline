import BowlineCore
import Foundation

/// Lists a directory for command-bar path completion: locally for local panes, over the pane's existing
/// ControlMaster for host panes. Never signs in and never prompts; every failure is just "no suggestions".
@MainActor
final class PathProbe {
    private var cache: [String: (at: Date, listing: String)] = [:]
    private static let ttl: TimeInterval = 10
    private static let timeout: TimeInterval = 2

    /// Whole bar lines (`line` with its last path token replaced), directories ending in `/`.
    func suggestions(for line: String, in session: TerminalSession) async -> [Suggestion] {
        guard let (token, range) = PathComplete.lastToken(of: line) else { return [] }
        let (dir, prefix) = PathComplete.split(token)
        guard !dir.isEmpty, let listing = await listing(of: dir, in: session) else { return [] }
        let head = String(line[..<range.lowerBound])
        // Only local names (this Mac's UTF-8 shell) may be non-ASCII; anything else is a remote listing.
        let isLocal = if case .local = session.kind { true } else { false }
        return PathComplete.parse(lsOutput: listing, prefix: prefix, asciiOnly: !isLocal).prefix(8).map {
            Suggestion(text: head + dir + PathComplete.escapeForLine($0), source: .path)
        }
    }

    /// One name per line, directories with a trailing `/`.
    private func listing(of dir: String, in session: TerminalSession) async -> String? {
        let key = "\(session.id)|\(dir)"
        if let hit = cache[key], Date.now.timeIntervalSince(hit.at) < Self.ttl { return hit.listing }
        let result: String?
        switch session.kind {
        case let .host(c, alias) where c.transport == .ssh:
            guard let conf = session.configFile else { return nil }
            result = await remote(dir: dir, configFile: conf, alias: alias)
        case .local:
            result = local(dir: dir, cwd: session.cwd)
        default:
            result = nil
        }
        if let result { cache[key] = (.now, result) }
        return result
    }

    private func local(dir: String, cwd: String?) -> String? {
        let path: String
        if dir.hasPrefix("~/") { path = NSHomeDirectory() + "/" + dir.dropFirst(2) }
        else if dir.hasPrefix("/") { path = dir }
        else if let cwd { path = cwd + "/" + dir }
        else { return nil }
        guard let names = try? FileManager.default.contentsOfDirectory(atPath: path) else { return nil }
        return names.filter { !$0.hasPrefix(".") }.sorted().map { name in
            var isDir: ObjCBool = false
            FileManager.default.fileExists(atPath: path + "/" + name, isDirectory: &isDir)
            return isDir.boolValue ? name + "/" : name
        }.joined(separator: "\n")
    }

    /// `ssh -O check` first: without a live master a fresh login would be needed, and that is never done here.
    /// The config's own ControlPath (`%C`, same alias) finds the terminal's master, so no `-S` is needed.
    private func remote(dir: String, configFile: URL, alias: String) async -> String? {
        let env = Launch.baseEnvironment(ProcessInfo.processInfo.environment)
        // The master's socket path as the session config resolves it (`ssh -G` is offline).
        guard PathComplete.isProbeSafe(dir: dir),
              let g = await Self.run(["-F", configFile.path, "-G", alias], env: env),
              let line = g.split(separator: "\n").first(where: { $0.hasPrefix("controlpath ") }),
              case let control = String(line.dropFirst("controlpath ".count)), control != "none",
              let args = PathComplete.lsArguments(configPath: configFile.path, alias: alias, controlPath: control, dir: dir),
              await Self.run(["-F", configFile.path, "-o", "ControlPath=" + control, "-O", "check", alias], env: env) != nil
        else { return nil }
        return await Self.run(args, env: env)
    }

    /// stdout of `/usr/bin/ssh`, or nil on a non-zero exit or after the timeout (the process is killed).
    nonisolated private static func run(_ args: [String], env: [String: String]) async -> String? {
        await withCheckedContinuation { cont in
            DispatchQueue.global().async {
                let p = Process()
                p.executableURL = URL(filePath: "/usr/bin/ssh")
                p.arguments = args
                p.environment = env
                let out = Pipe()
                p.standardOutput = out
                p.standardError = FileHandle.nullDevice
                p.standardInput = FileHandle.nullDevice
                do { try p.run() } catch { return cont.resume(returning: nil) }
                nonisolated(unsafe) let proc = p
                let kill = DispatchWorkItem { if proc.isRunning { proc.terminate() } }
                DispatchQueue.global().asyncAfter(deadline: .now() + timeout, execute: kill)
                let data = out.fileHandleForReading.readDataToEndOfFile()
                p.waitUntilExit()
                kill.cancel()
                cont.resume(returning: p.terminationStatus == 0 ? String(decoding: data, as: UTF8.self) : nil)
            }
        }
    }
}
