import AppKit
import BowlineCore
import SwiftUI

/// The SFTP tab: two file panes side by side, edited-file banners on top, transfers below.
struct SFTPView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        @Bindable var model = model
        VStack(spacing: 0) {
            ForEach(model.edits.filter(\.changed)) { edit in
                HStack {
                    Image(systemName: "square.and.arrow.up").foregroundStyle(Color.accentColor)
                    Text("“\(edit.local.lastPathComponent)” changed. Upload it to \(edit.hostName)?").lineLimit(1)
                    Spacer()
                    Button("Ignore") { model.ignoreChanges(edit) }
                    Button("Upload") { model.upload(edit) }.buttonStyle(.borderedProminent)
                }
                .controlSize(.small)
                .padding(.horizontal, 12)
                .padding(.vertical, 6)
                .background(Color.accentColor.opacity(0.1))
                Divider()
            }
            HSplitView {
                FilePaneView(pane: model.filePanes[0], other: model.filePanes[1])
                FilePaneView(pane: model.filePanes[1], other: model.filePanes[0])
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            if !model.transfers.isEmpty {
                Divider()
                TransfersView().frame(height: min(CGFloat(model.transfers.count) * 44 + 34, 200))
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .sheet(item: $model.conflict) { ConflictSheet(prompt: $0) }
    }
}

private struct FilePaneView: View {
    @Environment(AppModel.self) private var model
    @Bindable var pane: FilePane
    let other: FilePane
    @State private var pathText = ""
    @State private var renaming: String?
    @State private var newName = ""
    @State private var creatingFolder = false
    @State private var permissions: FileEntry?
    @State private var pendingDelete: Set<String> = []
    @State private var dropTargeted = false

    private var hosts: [Host] {
        model.vault.hosts.filter { model.vault.resolve($0).transport != .telnet }
            .sorted { $0.displayName.localizedStandardCompare($1.displayName) == .orderedAscending }
    }

    private var bookmarks: [String] {
        model.vault.hosts.first { $0.id == pane.hostID }?.bookmarks ?? []
    }

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider()
            content
        }
        .frame(minWidth: 340, maxWidth: .infinity, maxHeight: .infinity)
        .focusedValue(\.filePane, pane)
        .onChange(of: pane.path, initial: true) { pathText = pane.path }
        .alert("Rename", isPresented: Binding(get: { renaming != nil }, set: { if !$0 { renaming = nil } })) {
            TextField("Name", text: $newName)
            Button("Rename") { if let renaming { model.rename(renaming, to: newName, in: pane) } }
            Button("Cancel", role: .cancel) {}
        }
        .alert("New Folder", isPresented: $creatingFolder) {
            TextField("Name", text: $newName)
            Button("Create") { if !newName.isEmpty, !newName.contains("/") { model.mkdir(newName, in: pane) } }
            Button("Cancel", role: .cancel) {}
        }
        .sheet(item: $permissions) { entry in
            PermissionsSheet(name: entry.name, mode: entry.attributes.permissions) { model.chmod(entry.name, mode: $0, in: pane) }
        }
        .confirmationDialog(deleteTitle, isPresented: Binding(get: { !pendingDelete.isEmpty }, set: { if !$0 { pendingDelete = [] } })) {
            Button(pane.isLocal ? "Move to Trash" : "Delete", role: .destructive) {
                model.delete(pendingDelete, in: pane)
                pendingDelete = []
            }
        } message: {
            Text(pane.isLocal ? "You can put them back from the Trash." : "Folders are deleted with everything in them. This can't be undone.")
        }
    }

    private var deleteTitle: String {
        pendingDelete.count == 1 ? "Delete “\(pendingDelete.first!)”?" : "Delete \(pendingDelete.count) items?"
    }

    // MARK: Header

    private var header: some View {
        HStack(spacing: 6) {
            Menu {
                Button("This Mac") { model.open(.local, in: pane) }
                if !hosts.isEmpty {
                    Section("Hosts") {
                        ForEach(hosts) { host in Button(host.displayName) { model.open(.host(host.id), in: pane) } }
                    }
                }
            } label: {
                Label(pane.title.isEmpty ? "Choose…" : pane.title, systemImage: pane.isLocal ? "laptopcomputer" : "server.rack")
            }
            .fixedSize()
            .help("Show this Mac or a host")
            Button { Task { await model.go(pane, to: RemotePath.parent(pane.path)) } } label: { Image(systemName: "chevron.up") }
                .disabled(pane.volume == nil || pane.path == "/")
                .help("Enclosing folder")
            TextField("Path", text: $pathText)
                .textFieldStyle(.roundedBorder)
                .font(.system(.callout, design: .monospaced))
                .onSubmit { Task { await model.go(pane, to: pathText) } }
                .disabled(pane.volume == nil)
            if pane.hostID != nil {
                Menu {
                    Button(bookmarks.contains(pane.path) ? "Remove Bookmark" : "Bookmark This Folder") { model.toggleBookmark(pane) }
                        .disabled(pane.path.isEmpty)
                    if !bookmarks.isEmpty {
                        Divider()
                        ForEach(bookmarks, id: \.self) { path in Button(path) { Task { await model.go(pane, to: path) } } }
                    }
                } label: {
                    Image(systemName: bookmarks.contains(pane.path) ? "bookmark.fill" : "bookmark")
                }
                .fixedSize()
                .help("Bookmarks")
            }
            Menu {
                Button("New Folder…") { newName = ""; creatingFolder = true }
                Toggle("Show Hidden Files", isOn: $pane.showHidden)
                Button("Refresh") { model.refresh(pane) }
            } label: {
                Image(systemName: "ellipsis.circle")
            }
            .fixedSize()
            .disabled(pane.volume == nil)
        }
        .menuStyle(.borderlessButton)
        .buttonStyle(.borderless)
        .padding(.horizontal, 10)
        .frame(height: 40)
    }

    // MARK: Content

    @ViewBuilder
    private var content: some View {
        if pane.source == .none {
            ContentUnavailableView {
                Label("No host", systemImage: "server.rack")
            } description: {
                Text("Browse a host's files over SFTP, or this Mac's.")
            } actions: {
                Menu("Choose a Host") {
                    Button("This Mac") { model.open(.local, in: pane) }
                    ForEach(hosts) { host in Button(host.displayName) { model.open(.host(host.id), in: pane) } }
                }
                .fixedSize()
            }
        } else if let busy = pane.busy {
            ProgressView(busy).frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if pane.volume == nil, let error = pane.error {
            ContentUnavailableView {
                Label("Can't connect", systemImage: "exclamationmark.triangle")
            } description: {
                Text(error)
            } actions: {
                Button("Try Again") { model.open(pane.source, in: pane) }
            }
        } else {
            VStack(spacing: 0) {
                if let error = pane.error {
                    HStack {
                        Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                        Text(error).lineLimit(2).textSelection(.enabled)
                        Spacer()
                        if !pane.isLocal { Button("Reconnect") { model.open(pane.source, in: pane) } }
                        Button { pane.error = nil } label: { Image(systemName: "xmark") }.buttonStyle(.borderless)
                    }
                    .font(.callout)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 6)
                    .background(.orange.opacity(0.12))
                }
                table
            }
        }
    }

    private var table: some View {
        Table(of: FileEntry.self, selection: $pane.selection) {
            TableColumn("Name") { e in
                Label(e.name, systemImage: e.attributes.isDirectory ? "folder.fill" : e.attributes.isSymlink ? "arrow.up.right.square" : "doc")
                    .labelStyle(FileLabelStyle(folder: e.attributes.isDirectory))
            }
            TableColumn("Size") { e in
                Text(e.attributes.isDirectory ? "--" : ByteCountFormatter.string(fromByteCount: e.attributes.size, countStyle: .file))
                    .foregroundStyle(.secondary).monospacedDigit()
            }
            .width(min: 60, ideal: 76)
            TableColumn("Modified") { e in
                Text(e.attributes.modified?.formatted(date: .abbreviated, time: .shortened) ?? "").foregroundStyle(.secondary)
            }
            .width(min: 80, ideal: 140)
            TableColumn("Permissions") { e in
                Text(e.attributes.modeString).font(.system(.callout, design: .monospaced)).foregroundStyle(.secondary)
            }
            .width(min: 80, ideal: 92)
        } rows: {
            ForEach(pane.visible) { e in
                TableRow(e).draggable(dragItem(e))
            }
        }
        .contextMenu(forSelectionType: String.self) { names in
            menu(names)
        } primaryAction: { names in
            if names.count == 1, let name = names.first { model.activate(name, in: pane) }
        }
        .onDeleteCommand { pendingDelete = pane.selection }
        .dropDestination(for: URL.self) { urls, _ in
            model.drop(urls, on: pane)
            return !urls.isEmpty
        } isTargeted: { dropTargeted = $0 }
        .overlay { if dropTargeted { Rectangle().strokeBorder(Color.accentColor, lineWidth: 2).allowsHitTesting(false) } }
    }

    /// Local rows drag as file URLs (so Finder understands them); remote rows as `bowline-sftp://<pane>/<path>`,
    /// plus a file promise that Finder redeems by downloading the row.
    private func dragItem(_ e: FileEntry) -> DraggedFile {
        let path = pane.fullPath(e.name)
        let folder = e.attributes.isDirectory
        if pane.isLocal { return DraggedFile(url: URL(filePath: path), name: e.name, isDirectory: folder, download: nil) }
        var c = URLComponents()
        c.scheme = AppModel.dragScheme
        c.host = pane.id.uuidString
        c.path = path
        let url = c.url ?? URL(filePath: "/")
        guard let volume = pane.volume else { return DraggedFile(url: url, name: e.name, isDirectory: folder, download: nil) }
        let title = pane.title
        return DraggedFile(url: url, name: e.name, isDirectory: folder) { [model] in
            try await model.download(path, from: volume, title: title)
        }
    }

    @ViewBuilder
    private func menu(_ names: Set<String>) -> some View {
        let entries = pane.entries.filter { names.contains($0.name) }
        if let single = entries.first, entries.count == 1 {
            Button(single.attributes.isDirectory ? "Open Folder" : "Open") { model.activate(single.name, in: pane) }
            if !single.attributes.isDirectory {
                Button("Open With…") { openWith(single.name) }
            }
            Divider()
        }
        if !entries.isEmpty {
            Button("Copy to \(other.title.isEmpty ? "Other Side" : other.title)") {
                pane.selection = names
                model.copySelection(of: pane)
            }
            .disabled(other.volume == nil)
            Divider()
        }
        if let single = entries.first, entries.count == 1 {
            Button("Rename…") { newName = single.name; renaming = single.name }
            Button("Permissions…") { permissions = single }
        }
        Button("New Folder…") { newName = ""; creatingFolder = true }
        if !entries.isEmpty {
            Divider()
            Button(pane.isLocal ? "Move to Trash" : "Delete…", role: .destructive) { pendingDelete = names }
        }
    }

    private func openWith(_ name: String) {
        let panel = NSOpenPanel()
        panel.directoryURL = URL(filePath: "/Applications")
        panel.allowedContentTypes = [.application]
        panel.prompt = "Open"
        let ext = OpenWithMemory.extensionOf(name)
        let always = NSButton(checkboxWithTitle: "Always open “.\(ext)” files with this app", target: nil, action: nil)
        if !ext.isEmpty {
            let box = NSStackView(views: [always])
            box.edgeInsets = NSEdgeInsets(top: 8, left: 12, bottom: 8, right: 12)
            box.frame.size = box.fittingSize
            panel.accessoryView = box
            panel.isAccessoryViewDisclosed = true
        }
        guard panel.runModal() == .OK, let app = panel.url else { return }
        if !ext.isEmpty, always.state == .on { OpenWithMemory.remember(app, for: name) }
        model.openFile(name, in: pane, with: app)
    }
}

extension FocusedValues {
    /// The SFTP pane holding keyboard focus: View → Refresh (⌘R) and Show Hidden Files (⇧⌘.) act on it.
    @Entry var filePane: FilePane?
}

/// A dragged row. Bowline's panes read the URL; Finder takes a remote row's file promise, downloaded on drop.
private struct DraggedFile: Transferable {
    let url: URL
    let name: String
    let isDirectory: Bool
    let download: (@Sendable () async throws -> URL)?

    static var transferRepresentation: some TransferRepresentation {
        ProxyRepresentation { $0.url }
        FileRepresentation(exportedContentType: .folder, exporting: file)
            .exportingCondition { $0.download != nil && $0.isDirectory }
            .suggestedFileName { $0.name }
        FileRepresentation(exportedContentType: .data, exporting: file)
            .exportingCondition { $0.download != nil && !$0.isDirectory }
            .suggestedFileName { $0.name }
    }

    private static func file(_ item: DraggedFile) async throws -> SentTransferredFile {
        guard let download = item.download else { throw CancellationError() }
        return SentTransferredFile(try await download())
    }
}

private struct FileLabelStyle: LabelStyle {
    let folder: Bool

    func makeBody(configuration: Configuration) -> some View {
        HStack(spacing: 6) {
            configuration.icon.foregroundStyle(folder ? Color.accentColor : .secondary).frame(width: 16)
            configuration.title.lineLimit(1).truncationMode(.middle)
        }
    }
}

/// Owner / group / everyone × read / write / execute, plus the octal it adds up to.
private struct PermissionsSheet: View {
    @Environment(\.dismiss) private var dismiss
    let name: String
    @State var mode: UInt32
    let apply: (UInt32) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Permissions for “\(name)”").font(.headline)
            Grid(alignment: .leading, horizontalSpacing: 18, verticalSpacing: 8) {
                GridRow {
                    Text("")
                    ForEach(["Read", "Write", "Execute"], id: \.self) { Text($0).foregroundStyle(.secondary) }
                }
                ForEach(Array(["Owner", "Group", "Everyone"].enumerated()), id: \.offset) { row, who in
                    GridRow {
                        Text(who)
                        ForEach(0..<3) { col in
                            let bit = UInt32(0o400) >> UInt32(row * 3 + col)
                            Toggle("", isOn: Binding(get: { mode & bit != 0 }, set: { mode = $0 ? mode | bit : mode & ~bit }))
                                .labelsHidden()
                                .toggleStyle(.checkbox)
                        }
                    }
                }
            }
            Text("Octal: " + String(format: "%04o", mode)).font(.system(.callout, design: .monospaced)).foregroundStyle(.secondary)
            HStack {
                Spacer()
                Button("Cancel", role: .cancel) { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Apply") { apply(mode); dismiss() }.keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
        .frame(width: 340)
    }
}

private struct ConflictSheet: View {
    @Environment(AppModel.self) private var model
    let prompt: ConflictPrompt
    @State private var applyToAll = false

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("“\(prompt.name)” already exists").font(.headline)
            Text("A file or folder with this name is already in \(prompt.folder).").foregroundStyle(.secondary)
            Toggle("Apply to all", isOn: $applyToAll)
            HStack {
                Button("Skip") { reply(.skip) }.keyboardShortcut(.cancelAction)
                Spacer()
                Button("Keep Both") { reply(.keepBoth) }
                Button("Replace") { reply(.replace) }.keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
        .frame(width: 420)
        .interactiveDismissDisabled()
    }

    private func reply(_ choice: ConflictChoice) {
        model.conflict = nil
        prompt.reply(choice, applyToAll)
    }
}

private struct TransfersView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text("Transfers").font(.callout.weight(.semibold))
                Spacer()
                Button("Clear Finished") { model.clearFinishedTransfers() }
                    .disabled(!model.transfers.contains { !$0.isActive })
            }
            .buttonStyle(.borderless)
            .controlSize(.small)
            .padding(.horizontal, 12)
            .frame(height: 30)
            Divider()
            List(model.transfers.reversed()) { TransferRow(job: $0) }
                .listStyle(.plain)
        }
    }
}

private struct TransferRow: View {
    @Environment(AppModel.self) private var model
    let job: TransferJob

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: icon).foregroundStyle(color).frame(width: 16)
            VStack(alignment: .leading, spacing: 2) {
                HStack {
                    Text(job.name).lineLimit(1).truncationMode(.middle)
                    Spacer()
                    Text(status).font(.caption).foregroundStyle(.secondary).monospacedDigit().lineLimit(1)
                }
                if job.state == .running {
                    ProgressView(value: Double(job.done), total: Double(max(job.total, 1))).controlSize(.small)
                } else {
                    Text(job.route).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                }
            }
            if job.isActive {
                Button { model.cancel(job) } label: { Image(systemName: "xmark.circle.fill") }
                    .buttonStyle(.borderless)
                    .foregroundStyle(.secondary)
                    .help("Cancel")
            }
        }
    }

    private var icon: String {
        switch job.state {
        case .done: "checkmark.circle.fill"
        case .failed: "exclamationmark.triangle.fill"
        case .cancelled: "minus.circle"
        default: "arrow.left.arrow.right"
        }
    }

    private var color: SwiftUI.Color {
        switch job.state {
        case .done: .green
        case .failed: .orange
        default: .secondary
        }
    }

    private var status: String {
        let size = { ByteCountFormatter.string(fromByteCount: $0, countStyle: .file) }
        return switch job.state {
        case .queued: "Waiting"
        case .running: "\(size(job.done)) of \(size(job.total))"
        case .done: size(job.total)
        case .cancelled: "Cancelled"
        case let .failed(message): message
        }
    }
}
