import AppKit
import BowlineCore
import Observation
import Synchronization

/// One side of the SFTP tab: this Mac, or a host over SFTP.
@MainActor @Observable
final class FilePane: Identifiable {
    enum Source: Equatable {
        case none
        case local
        case host(UUID)
    }

    let id = UUID()
    var source = Source.none
    var title = ""
    var path = ""
    var entries: [FileEntry] = []
    var selection: Set<String> = []
    var showHidden = false
    var busy: String?
    var error: String?
    @ObservationIgnored var volume: (any FileVolume)?
    /// What the askpass broker needs to save a typed password to the right hop.
    @ObservationIgnored var connection: ResolvedConnection?
    /// Renewed on every `open`: it owns the attempt's prompts, so a superseded sign-in can't ask anything.
    @ObservationIgnored var owner = UUID()

    var hostID: UUID? { if case let .host(id) = source { id } else { nil } }

    /// Folders first, then by name; dotfiles only when asked.
    var visible: [FileEntry] {
        entries.filter { showHidden || !$0.name.hasPrefix(".") }.sorted {
            $0.attributes.isDirectory != $1.attributes.isDirectory ? $0.attributes.isDirectory
                : $0.name.localizedStandardCompare($1.name) == .orderedAscending
        }
    }

    func fullPath(_ name: String) -> String { RemotePath.join(path, name) }
}

@MainActor @Observable
final class TransferJob: Identifiable {
    enum State: Equatable {
        case queued, running, done, cancelled
        case failed(String)
    }

    let id = UUID()
    let name: String
    let route: String
    var state = State.queued
    var total: Int64 = 0
    var done: Int64 = 0
    @ObservationIgnored let source: any FileVolume
    @ObservationIgnored let sourcePath: String
    @ObservationIgnored let target: any FileVolume
    @ObservationIgnored let targetPath: String
    @ObservationIgnored var task: Task<Void, Never>?
    /// Called once when the job ends, however it ends.
    @ObservationIgnored var completion: ((State) -> Void)?

    init(name: String, route: String, source: any FileVolume, sourcePath: String, target: any FileVolume, targetPath: String) {
        self.name = name
        self.route = route
        self.source = source
        self.sourcePath = sourcePath
        self.target = target
        self.targetPath = targetPath
    }

    var isActive: Bool { state == .queued || state == .running }
}

/// Bytes copied so far; the UI hears about it once per MB, not once per 32 KB chunk.
private final class ByteCounter: Sendable {
    private let bytes = Atomic<Int64>(0)

    func add(_ n: Int) -> Int64? {
        let (total, _) = bytes.wrappingAdd(Int64(n), ordering: .relaxed)
        return (total - Int64(n)) >> 20 != total >> 20 ? total : nil
    }
}

/// A remote file opened in a local app: when its temp copy changes, a banner offers to upload it.
struct EditedFile: Identifiable {
    let id = UUID()
    let local: URL
    let remotePath: String
    let hostName: String
    let volume: any FileVolume
    var seen: Date
    var changed = false
}

enum ConflictChoice {
    case replace, keepBoth, skip
}

struct ConflictPrompt: Identifiable {
    let id = UUID()
    let name: String
    let folder: String
    let reply: (ConflictChoice, _ applyToAll: Bool) -> Void
}

extension AppModel {
    // MARK: Panes

    func open(_ source: FilePane.Source, in pane: FilePane) {
        (pane.volume as? SFTPClient)?.close()
        for p in prompts where p.sessionID == pane.owner { answer(p, with: nil) }
        pane.owner = UUID()
        let owner = pane.owner
        pane.source = source
        pane.volume = nil
        pane.connection = nil
        pane.entries = []
        pane.selection = []
        pane.error = nil
        pane.busy = nil
        switch source {
        case .none:
            pane.title = ""
        case .local:
            pane.title = "This Mac"
            pane.volume = LocalVolume()
            Task { await go(pane, to: nil) }
        case let .host(id):
            guard let host = vault.hosts.first(where: { $0.id == id }) else { return open(.none, in: pane) }
            pane.title = host.displayName
            pane.busy = "Connecting to \(host.displayName)…"
            Task {
                do {
                    let client = try await startSFTP(host, for: pane, owner: owner)
                    guard pane.owner == owner else { return client.close() }
                    pane.volume = client
                    await go(pane, to: nil)
                } catch where pane.owner == owner {
                    pane.error = "\(error)"
                } catch {}
                if pane.owner == owner { pane.busy = nil }
            }
        }
    }

    /// The right pane shows the host, and the SFTP tab comes forward.
    func browse(_ host: Host) {
        selection = .sftp
        let pane = filePanes[1]
        if pane.source != .host(host.id) || (pane.volume == nil && pane.busy == nil) { open(.host(host.id), in: pane) }
    }

    /// `ssh -s sftp` with the host's rendered config: it reuses an open terminal's ControlMaster, otherwise it signs
    /// in itself (prompts go to the broker, owned by the pane). The config is only read at start, so it goes right away.
    private func startSFTP(_ host: Host, for pane: FilePane, owner: UUID) async throws -> SFTPClient {
        let c = vault.resolve(host)
        guard c.transport != .telnet else { throw ToolError(message: "SFTP needs SSH, and this host uses Telnet.") }
        pane.connection = c
        let alias = SSHConfig.alias(for: host.id)
        let conf = try writeSessionConfig(c, alias: alias, name: "sftp-\(owner.uuidString)")
        defer { try? FileManager.default.removeItem(at: conf) }
        try await ensureKeysLoaded(for: c, session: owner)
        let token = registerAuth(AutoAnswerPolicy(connection: c), session: owner)
        defer { unregisterAuth(token) }
        let spec = Launch.sftp(configFile: conf, alias: alias, askpass: askpassEnv(token: token),
                               base: Launch.baseEnvironment(ProcessInfo.processInfo.environment))
        return try await SFTPClient.start(spec.executable, spec.args, environment: spec.environment)
    }

    /// Lists `path` (`nil` = home; `~/…` and relative paths are expanded) and makes it the pane's folder.
    func go(_ pane: FilePane, to path: String?) async {
        guard let volume = pane.volume else { return }
        do {
            var target = path?.trimmingCharacters(in: .whitespaces) ?? ""
            if target.isEmpty || target == "~" || target.hasPrefix("~/") {
                target = try await volume.home() + target.dropFirst()
            } else if !target.hasPrefix("/") {
                target = pane.fullPath(target)
            }
            let entries = try await volume.list(target)
            pane.path = target
            pane.entries = entries
            pane.selection = pane.selection.filter { name in entries.contains { $0.name == name } }
            pane.error = nil
        } catch {
            pane.error = "\(error)"
        }
    }

    func refresh(_ pane: FilePane) {
        Task { await go(pane, to: pane.path) }
    }

    /// Double-click: into a folder (or a symlink to one), else open the file.
    func activate(_ name: String, in pane: FilePane) {
        guard let entry = pane.entries.first(where: { $0.name == name }), let volume = pane.volume else { return }
        let path = pane.fullPath(name)
        Task {
            var a = entry.attributes
            if a.isSymlink, let target = try? await volume.stat(path) { a = target }
            if a.isDirectory { await go(pane, to: path) } else { openFile(name, in: pane, with: nil) }
        }
    }

    /// A local file opens directly; a remote one is downloaded to a temp folder first, then watched for saves.
    /// No app given: the one remembered for the extension (Settings → General), else the default.
    func openFile(_ name: String, in pane: FilePane, with app: URL?) {
        guard let volume = pane.volume else { return }
        let path = pane.fullPath(name)
        let app = app ?? OpenWithMemory.app(for: name)
        guard !pane.isLocal else { return launch(URL(filePath: path), with: app) }
        let local = tempCopy(of: name)
        let job = TransferJob(name: name, route: "\(pane.title) → Open", source: volume, sourcePath: path,
                              target: LocalVolume(), targetPath: local.path)
        let host = pane.title
        job.completion = { [weak self] state in
            guard let self, state == .done else { return }
            edits.append(EditedFile(local: local, remotePath: path, hostName: host, volume: volume,
                                    seen: Self.modified(local) ?? .distantPast))
            watchEdits()
            launch(local, with: app)
        }
        enqueue(job)
    }

    /// A remote row dropped on Finder (a file promise): downloads it, visibly in Transfers, to a temp copy Finder takes.
    func download(_ path: String, from volume: any FileVolume, title: String) async throws -> URL {
        let name = (path as NSString).lastPathComponent
        let local = tempCopy(of: name)
        let job = TransferJob(name: name, route: "\(title) → Finder", source: volume, sourcePath: path,
                              target: LocalVolume(), targetPath: local.path)
        let state = await withCheckedContinuation { c in
            job.completion = { c.resume(returning: $0) }
            enqueue(job)
        }
        if case let .failed(message) = state { throw ToolError(message: message) }
        guard state == .done else { throw CancellationError() }
        return local
    }

    /// A fresh private folder per copy, so two files with the same name never collide.
    private func tempCopy(of name: String) -> URL {
        let url = editDirectory.appending(path: UUID().uuidString).appending(path: name)
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true,
                                                 attributes: [.posixPermissions: 0o700])
        return url
    }

    private func launch(_ url: URL, with app: URL?) {
        if let app {
            NSWorkspace.shared.open([url], withApplicationAt: app, configuration: NSWorkspace.OpenConfiguration())
        } else {
            NSWorkspace.shared.open(url)
        }
    }

    func mkdir(_ name: String, in pane: FilePane) {
        perform(pane) { try await $0.mkdir(pane.fullPath(name)) }
    }

    func rename(_ name: String, to newName: String, in pane: FilePane) {
        guard newName != name, !newName.isEmpty, !newName.contains("/") else { return }
        perform(pane) { try await $0.rename(pane.fullPath(name), to: pane.fullPath(newName)) }
    }

    func chmod(_ name: String, mode: UInt32, in pane: FilePane) {
        perform(pane) { try await $0.chmod(pane.fullPath(name), mode: mode) }
    }

    /// Local items go to the Trash; remote ones are deleted for good (the UI confirms first).
    func delete(_ names: Set<String>, in pane: FilePane) {
        let doomed = pane.entries.filter { names.contains($0.name) }
        perform(pane) { volume in
            for e in doomed {
                if let local = volume as? LocalVolume {
                    try local.trash(pane.fullPath(e.name))
                } else {
                    try await volume.delete(pane.fullPath(e.name), isDirectory: e.attributes.isDirectory)
                }
            }
        }
    }

    private func perform(_ pane: FilePane, _ body: @escaping (any FileVolume) async throws -> Void) {
        guard let volume = pane.volume else { return }
        Task {
            do { try await body(volume) } catch { pane.error = "\(error)" }
            let error = pane.error
            await go(pane, to: pane.path)
            if pane.error == nil { pane.error = error } // the refresh mustn't hide why the action failed
        }
    }

    func toggleBookmark(_ pane: FilePane) {
        guard let id = pane.hostID, let i = vault.hosts.firstIndex(where: { $0.id == id }) else { return }
        var marks = vault.hosts[i].bookmarks ?? []
        if let j = marks.firstIndex(of: pane.path) { marks.remove(at: j) } else { marks.append(pane.path) }
        vault.hosts[i].bookmarks = marks.isEmpty ? nil : marks
    }

    // MARK: Transfers

    /// Copies `paths` (on `source`) into `pane`'s folder. Names already there ask Replace / Keep Both / Skip.
    func copy(_ paths: [String], from source: any FileVolume, title: String, into pane: FilePane) async {
        guard let target = pane.volume, !paths.isEmpty else { return }
        let folder = pane.path
        var taken = Set((try? await target.list(folder))?.map(\.name) ?? [])
        var always: ConflictChoice?
        for path in paths where !(Self.same(target, source) && RemotePath.parent(path) == folder) { // onto its own folder
            let name = (path as NSString).lastPathComponent
            var destination = name
            if taken.contains(name) {
                let choice: ConflictChoice
                if let always { choice = always } else {
                    let (picked, all) = await withCheckedContinuation { c in
                        conflict = ConflictPrompt(name: name, folder: folder) { c.resume(returning: ($0, $1)) }
                    }
                    choice = picked
                    if all { always = picked }
                }
                switch choice {
                case .skip: continue
                case .keepBoth: destination = RemotePath.uniqueName(name, taken: taken)
                case .replace: break
                }
            }
            taken.insert(destination)
            enqueue(TransferJob(name: name, route: "\(title) → \(pane.title)", source: source, sourcePath: path,
                                target: target, targetPath: RemotePath.join(folder, destination)))
        }
    }

    /// The selection, to the other pane's folder.
    func copySelection(of pane: FilePane) {
        guard let source = pane.volume, let other = filePanes.first(where: { $0 !== pane }) else { return }
        let paths = pane.visible.filter { pane.selection.contains($0.name) }.map { pane.fullPath($0.name) }
        Task { await copy(paths, from: source, title: pane.title, into: other) }
    }

    /// Files from Finder, or rows dragged from either pane (`bowline-sftp://<pane id>/<path>`).
    func drop(_ urls: [URL], on pane: FilePane) {
        Task {
            let local = urls.filter(\.isFileURL).map(\.path)
            await copy(local, from: LocalVolume(), title: "This Mac", into: pane)
            for source in filePanes {
                let paths = urls.filter { $0.scheme == Self.dragScheme && $0.host()?.lowercased() == source.id.uuidString.lowercased() }
                    .map { URLComponents(url: $0, resolvingAgainstBaseURL: false)?.path ?? "" }
                if let volume = source.volume { await copy(paths, from: volume, title: source.title, into: pane) }
            }
        }
    }

    static let dragScheme = "bowline-sftp"

    func enqueue(_ job: TransferJob) {
        transfers.append(job)
        pumpTransfers()
    }

    /// Two at a time.
    private func pumpTransfers() {
        while transfers.count(where: { $0.state == .running }) < 2, let job = transfers.first(where: { $0.state == .queued }) {
            job.state = .running
            job.task = Task { await run(job) }
        }
    }

    private func run(_ job: TransferJob) async {
        let counter = ByteCounter()
        do {
            let plan = try await Transfer.plan(job.source, job.sourcePath)
            job.total = plan.reduce(0) { $0 + $1.size }
            try await Transfer.run(plan, from: job.source, job.sourcePath, to: job.target, job.targetPath) { n in
                if let total = counter.add(n) { Task { @MainActor in job.done = total } }
            }
            job.done = job.total
            job.state = .done
        } catch {
            job.state = error is CancellationError || Task.isCancelled ? .cancelled : .failed("\(error)")
        }
        finish(job)
        let folder = RemotePath.parent(job.targetPath)
        for pane in filePanes where pane.path == folder && Self.same(pane.volume, job.target) { refresh(pane) }
        pumpTransfers()
    }

    private static func same(_ a: (any FileVolume)?, _ b: any FileVolume) -> Bool {
        if let x = a as? SFTPClient, let y = b as? SFTPClient { return x === y }
        return a is LocalVolume && b is LocalVolume
    }

    func cancel(_ job: TransferJob) {
        if job.state == .queued {
            job.state = .cancelled
            finish(job) // it never runs, so `run` won't tell anyone waiting on it
        }
        job.task?.cancel()
    }

    private func finish(_ job: TransferJob) {
        let completion = job.completion
        job.completion = nil
        completion?(job.state)
    }

    func clearFinishedTransfers() {
        transfers.removeAll { !$0.isActive }
    }

    // MARK: Edit and upload

    var editDirectory: URL { FileManager.default.temporaryDirectory.appending(path: "Bowline-edit") }

    /// ponytail: polls every 2 s while files are open; a DispatchSource per file if many are open at once.
    private func watchEdits() {
        guard editWatch == nil else { return }
        editWatch = Task {
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(2))
                for i in edits.indices {
                    if let m = Self.modified(edits[i].local), m > edits[i].seen {
                        edits[i].seen = m
                        edits[i].changed = true
                    }
                }
            }
        }
    }

    func upload(_ edit: EditedFile) {
        guard let i = edits.firstIndex(where: { $0.id == edit.id }) else { return }
        edits[i].changed = false
        enqueue(TransferJob(name: edit.local.lastPathComponent, route: "Upload → \(edit.hostName)", source: LocalVolume(),
                            sourcePath: edit.local.path, target: edit.volume, targetPath: edit.remotePath))
    }

    func ignoreChanges(_ edit: EditedFile) {
        if let i = edits.firstIndex(where: { $0.id == edit.id }) { edits[i].changed = false }
    }

    private static func modified(_ url: URL) -> Date? {
        try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate
    }

    /// Edited temp copies stay: one may hold saved changes not uploaded yet. macOS purges the temp folder itself.
    func shutdownFiles() {
        for pane in filePanes { (pane.volume as? SFTPClient)?.close() }
    }
}

extension FilePane {
    var isLocal: Bool { source == .local }
}

/// Apps picked with Open With… → "Always open", by lowercased extension. Settings → General lists them.
enum OpenWithMemory {
    static let key = "openWithApps"

    static func decode(_ data: Data) -> [String: String] {
        (try? JSONDecoder().decode([String: String].self, from: data)) ?? [:]
    }

    static func encode(_ apps: [String: String]) -> Data { (try? JSONEncoder().encode(apps)) ?? Data() }

    static func extensionOf(_ name: String) -> String { (name as NSString).pathExtension.lowercased() }

    /// The remembered app, while it is still installed.
    static func app(for name: String) -> URL? {
        let ext = extensionOf(name)
        guard !ext.isEmpty, let path = decode(UserDefaults.standard.data(forKey: key) ?? Data())[ext],
              FileManager.default.fileExists(atPath: path) else { return nil }
        return URL(filePath: path)
    }

    static func remember(_ app: URL, for name: String) {
        var apps = decode(UserDefaults.standard.data(forKey: key) ?? Data())
        apps[extensionOf(name)] = app.path
        UserDefaults.standard.set(encode(apps), forKey: key)
    }
}
