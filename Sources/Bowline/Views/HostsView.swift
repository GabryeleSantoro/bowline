import AppKit
import BowlineCore
import SwiftUI

enum SidebarItem: Hashable {
    case all
    case group(UUID)
    case keys
    case identities
    case knownHosts
    case forwards
    case logs

    var groupID: UUID? { if case let .group(id) = self { id } else { nil } }
}

struct HostsView: View {
    @Environment(AppModel.self) private var model
    @State private var selectedHosts: Set<UUID> = []
    @State private var query = ""
    @State private var tagFilter: Set<String> = []
    @State private var pendingDelete: Set<UUID> = []
    @FocusState private var searchFocused: Bool

    private var sidebar: SidebarItem? {
        get { model.sidebar }
        nonmutating set { model.sidebar = newValue }
    }

    private var hosts: [Host] {
        model.vault.hosts(inGroup: sidebar?.groupID, query: query, tags: tagFilter)
            .sorted { $0.displayName.localizedStandardCompare($1.displayName) == .orderedAscending }
    }

    var body: some View {
        HStack(spacing: 0) {
            sidebarList
                .frame(width: 220)
            Divider()
            VStack(spacing: 0) {
                switch sidebar {
                case .keys: KeysView()
                case .identities: IdentitiesView()
                case .knownHosts: KnownHostsView()
                case .forwards: ForwardsView()
                case .logs: LogsView()
                default:
                    header
                    Divider()
                    hostList
                }
            }
        }
        .onChange(of: model.searchFocusRequest) {
            if [.keys, .identities, .knownHosts, .forwards, .logs].contains(sidebar) { sidebar = .all }
            DispatchQueue.main.async { searchFocused = true } // the field exists only once the hosts screen is back
        }
        .confirmationDialog(pendingDelete.count == 1 ? "Delete this host?" : "Delete \(pendingDelete.count) hosts?",
                            isPresented: Binding(get: { !pendingDelete.isEmpty }, set: { if !$0 { pendingDelete = [] } })) {
            Button("Delete", role: .destructive) {
                model.deleteHosts(pendingDelete)
                selectedHosts.subtract(pendingDelete)
                pendingDelete = []
            }
        } message: {
            Text("Saved passwords for these hosts are deleted too.")
        }
    }

    // MARK: Sidebar

    private var sidebarList: some View {
        List(selection: Bindable(model).sidebar) {
            Label("All Hosts", systemImage: "server.rack")
                .badge(model.vault.hosts.count)
                .tag(SidebarItem.all)
                .dropDestination(for: String.self) { items, _ in drop(items, into: nil) }
            Label("Port Forwarding", systemImage: "arrow.left.arrow.right")
                .badge(model.activeForwardCount)
                .help("Rules running now")
                .tag(SidebarItem.forwards)
            Label("Session Logs", systemImage: "text.document")
                .tag(SidebarItem.logs)
            Section("Groups") {
                if model.vault.groups.isEmpty {
                    Button { newGroup() } label: { Label("New Group", systemImage: "plus") }
                        .buttonStyle(.plain)
                        .foregroundStyle(.secondary)
                }
                OutlineGroup(model.vault.groupTree(), children: \.children) { node in
                    Label(node.group.label, systemImage: "folder")
                        .badge(model.vault.hosts(inGroup: node.id, query: "", tags: []).count)
                        .tag(SidebarItem.group(node.id))
                        .dropDestination(for: String.self) { items, _ in drop(items, into: node.id) }
                        .contextMenu { groupMenu(node.group) }
                }
            }
            if !model.vault.allTags.isEmpty {
                Section("Tags") {
                    ForEach(model.vault.allTags, id: \.self) { tag in
                        Toggle(isOn: Binding(get: { tagFilter.contains(tag) },
                                             set: { if $0 { tagFilter.insert(tag) } else { tagFilter.remove(tag) } })) {
                            Text(tag)
                        }
                        .toggleStyle(.checkbox)
                        .contextMenu {
                            Button("Remove Tag from All Hosts", role: .destructive) { removeTag(tag) }
                        }
                    }
                }
            }
            Section("Keychain") {
                Label("Keys", systemImage: "key")
                    .badge(model.vault.keys.count)
                    .tag(SidebarItem.keys)
                Label("Identities", systemImage: "person.crop.circle")
                    .badge(model.vault.identities.count)
                    .tag(SidebarItem.identities)
                Label("Known Hosts", systemImage: "checkmark.shield")
                    .tag(SidebarItem.knownHosts)
            }
        }
        .listStyle(.sidebar)
    }

    @ViewBuilder
    private func groupMenu(_ group: HostGroup) -> some View {
        Button("Quick Connect") { model.connect(group: group.id) }
        Button("Quick Connect in Split View") { model.connectInSplit(model.vault.hosts(inGroup: group.id, query: "", tags: [])) }
        Divider()
        Button("Edit Group…") { model.groupDraft = .init(group: group, isNew: false) }
        Button("New Subgroup…") { model.groupDraft = .init(group: HostGroup(label: "", parentID: group.id), isNew: true) }
        Button("New Host in Group…") { newHost(in: group.id) }
        Divider()
        Button("Delete Group", role: .destructive) {
            if sidebar == .group(group.id) { sidebar = .all }
            model.deleteGroup(group.id)
        }
    }

    private func drop(_ items: [String], into groupID: UUID?) -> Bool {
        let ids = items.compactMap(UUID.init(uuidString:))
        model.move(hosts: ids, to: groupID)
        return !ids.isEmpty
    }

    private func removeTag(_ tag: String) {
        var v = model.vault
        for i in v.hosts.indices { v.hosts[i].tags.removeAll { $0 == tag } }
        model.vault = v
        tagFilter.remove(tag)
    }

    // MARK: Hosts

    private var header: some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 1) {
                Text(sidebarTitle).font(.title3.weight(.semibold)).lineLimit(1)
                Text(countText).font(.caption).foregroundStyle(.secondary).monospacedDigit()
            }
            Spacer(minLength: 12)
            searchField.frame(maxWidth: 260)
            Menu {
                Button("New Host") { newHost(in: sidebar?.groupID) }
                Button("New Group") { newGroup() }
                Divider()
                Menu("Import Hosts") { ImportMenuItems(model: model) }
            } label: {
                Label("New Host", systemImage: "plus")
            } primaryAction: {
                newHost(in: sidebar?.groupID)
            }
            .fixedSize()
            .help("New host (⌘N) · New group (⇧⌘N)")
        }
        .padding(.horizontal, 16)
        .frame(height: 54)
    }

    private var countText: String {
        let total = model.vault.hosts(inGroup: sidebar?.groupID, query: "", tags: []).count
        let noun = total == 1 ? "host" : "hosts"
        return hosts.count == total ? "\(total) \(noun)" : "\(hosts.count) of \(total) \(noun)"
    }

    /// ⌘T focuses this; Return connects to the top match, Escape clears.
    private var searchField: some View {
        HStack(spacing: 6) {
            Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
            TextField("Search hosts", text: $query)
                .textFieldStyle(.plain)
                .focused($searchFocused)
                .onSubmit { if !query.isEmpty, let host = hosts.first { model.connect(host) } }
                .onExitCommand { query = ""; searchFocused = false }
            if !query.isEmpty {
                Button { query = "" } label: { Image(systemName: "xmark.circle.fill") }
                    .buttonStyle(.plain)
                    .foregroundStyle(.tertiary)
                    .help("Clear search")
            } else {
                Text("⌘T").font(.caption).foregroundStyle(.tertiary)
            }
        }
        .padding(.horizontal, 9)
        .frame(height: 28)
        .background(Color.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 7))
        .overlay(RoundedRectangle(cornerRadius: 7)
            .strokeBorder(searchFocused ? Color.accentColor.opacity(0.7) : .clear, lineWidth: 1.5))
        .animation(.easeOut(duration: 0.15), value: searchFocused)
    }

    private var hostList: some View {
        List(selection: $selectedHosts) {
            ForEach(hosts) { host in
                HostRow(host: host, resolved: model.vault.resolve(host),
                        groupPath: sidebar == .all ? groupPath(host.groupID) : nil) { model.connect(host) }
                    .tag(host.id)
                    .draggable(host.id.uuidString)
            }
        }
        .listStyle(.inset)
        .contextMenu(forSelectionType: UUID.self) { ids in
            hostMenu(ids)
        } primaryAction: { ids in
            connect(ids)
        }
        .overlay {
            if hosts.isEmpty {
                if model.vault.hosts.isEmpty {
                    ContentUnavailableView {
                        Label("No hosts yet", systemImage: "server.rack")
                    } description: {
                        Text("Add a server to connect over SSH, or open a shell on this Mac.")
                    } actions: {
                        HStack {
                            Button("New Host") { newHost(in: sidebar?.groupID) }
                                .buttonStyle(.borderedProminent)
                            Menu("Import") { ImportMenuItems(model: model) }.fixedSize()
                            Button("Local Terminal") { model.openLocalTerminal() }
                        }
                        .controlSize(.large)
                    }
                } else if !query.isEmpty || !tagFilter.isEmpty {
                    ContentUnavailableView.search(text: query)
                } else {
                    ContentUnavailableView {
                        Label("Empty group", systemImage: "folder")
                    } description: {
                        Text("Drag hosts here, or add a new one.")
                    } actions: {
                        Button("New Host") { newHost(in: sidebar?.groupID) }
                    }
                }
            }
        }
    }

    private func groupPath(_ id: UUID?) -> String? {
        guard let id else { return nil }
        return model.vault.ancestors(of: id).reversed().map(\.label).joined(separator: " / ")
    }

    private var sidebarTitle: String {
        groupPath(sidebar?.groupID) ?? "All Hosts"
    }

    @ViewBuilder
    private func hostMenu(_ ids: Set<UUID>) -> some View {
        let selected = model.vault.hosts.filter { ids.contains($0.id) }
        if !selected.isEmpty {
            Button(selected.count == 1 ? "Connect" : "Connect to \(selected.count) Hosts") { connect(ids) }
            if selected.count > 1 {
                Button("Connect in Split View") { model.connectInSplit(hosts.filter { ids.contains($0.id) }) }
            }
            if let host = selected.first, selected.count == 1 {
                Divider()
                if model.vault.resolve(host).transport == .ssh {
                    Button("Connect with Debug Log") { model.connect(host, verbose: true) }
                }
                if model.vault.resolve(host).transport != .telnet {
                    Button("Browse Files (SFTP)") { model.browse(host) }
                }
                Button("Edit…") { model.hostDraft = .init(host: host, isNew: false) }
                Button("Duplicate") { model.duplicate(host) }
                Button("Copy SSH Command") {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(model.sshCommand(for: host), forType: .string)
                }
            }
            Divider()
            Button("Delete…", role: .destructive) { pendingDelete = ids }
        }
    }

    private func connect(_ ids: Set<UUID>) {
        for host in hosts where ids.contains(host.id) { model.connect(host) }
    }

    private func newHost(in groupID: UUID?) {
        model.hostDraft = .init(host: Host(label: "", address: "", groupID: groupID), isNew: true)
    }

    private func newGroup() {
        model.groupDraft = .init(group: HostGroup(label: "", parentID: sidebar?.groupID), isNew: true)
    }
}

extension Host {
    var displayName: String { label.isEmpty ? address : label }
}

private struct HostRow: View {
    let host: Host
    let resolved: ResolvedConnection
    let groupPath: String?
    let connect: () -> Void
    @State private var hovering = false

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: "server.rack")
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(Color.accentColor)
                .frame(width: 32, height: 32)
                .background(Color.accentColor.opacity(0.14), in: RoundedRectangle(cornerRadius: 8))
            VStack(alignment: .leading, spacing: 2) {
                Text(host.displayName)
                    .font(.body.weight(.medium))
                    .lineLimit(1)
                HStack(spacing: 6) {
                    if let key = resolved.key {
                        Image(systemName: "key.fill").help("Signs in with key “\(key.label)”")
                    }
                    Text(target).monospacedDigit()
                    if let groupPath {
                        Text("·")
                        Label(groupPath, systemImage: "folder").labelStyle(.titleAndIcon)
                    }
                }
                .font(.callout)
                .foregroundStyle(.secondary)
                .lineLimit(1)
            }
            Spacer(minLength: 8)
            ForEach(host.tags, id: \.self) { tag in
                Text(tag)
                    .font(.caption.weight(.medium))
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(Color.primary.opacity(0.07), in: RoundedRectangle(cornerRadius: 4))
            }
            // Always laid out so tags don't shift; only visible on hover.
            Button("Connect", action: connect)
                .controlSize(.small)
                .opacity(hovering ? 1 : 0)
                .allowsHitTesting(hovering)
        }
        .padding(.vertical, 4)
        .contentShape(Rectangle())
        .onHover { hovering = $0 }
    }

    private var target: String {
        let user = resolved.username.map { "\($0)@" } ?? ""
        let port = resolved.port == VaultData.defaultPort ? "" : ":\(resolved.port)"
        return "\(user)\(resolved.address)\(port)"
    }
}
