import AppKit
import BastionCore
import SwiftUI

enum SidebarItem: Hashable {
    case all
    case group(UUID)

    var groupID: UUID? { if case let .group(id) = self { id } else { nil } }
}

struct HostsView: View {
    @Environment(AppModel.self) private var model
    @State private var sidebar: SidebarItem? = .all
    @State private var selectedHosts: Set<UUID> = []
    @State private var query = ""
    @State private var tagFilter: Set<String> = []
    @State private var pendingDelete: Set<UUID> = []
    @FocusState private var searchFocused: Bool

    private var hosts: [Host] {
        model.vault.hosts(inGroup: sidebar?.groupID, query: query, tags: tagFilter)
            .sorted { $0.label.localizedStandardCompare($1.label) == .orderedAscending }
    }

    var body: some View {
        NavigationSplitView {
            sidebarList
                .navigationSplitViewColumnWidth(min: 180, ideal: 220)
        } detail: {
            hostList
        }
        .onChange(of: model.searchFocusRequest) { searchFocused = true }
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
        List(selection: $sidebar) {
            Label("All Hosts", systemImage: "server.rack")
                .tag(SidebarItem.all)
                .dropDestination(for: String.self) { items, _ in drop(items, into: nil) }
            Section("Groups") {
                OutlineGroup(model.vault.groupTree(), children: \.children) { node in
                    Label(node.group.label, systemImage: "folder")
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
                            Label(tag, systemImage: "tag")
                        }
                        .toggleStyle(.checkbox)
                        .contextMenu {
                            Button("Remove Tag from All Hosts", role: .destructive) { removeTag(tag) }
                        }
                    }
                }
            }
        }
    }

    @ViewBuilder
    private func groupMenu(_ group: HostGroup) -> some View {
        Button("Quick Connect") { model.connect(group: group.id) }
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

    private var hostList: some View {
        List(selection: $selectedHosts) {
            ForEach(hosts) { host in
                HostRow(host: host, resolved: model.vault.resolve(host))
                    .tag(host.id)
                    .draggable(host.id.uuidString)
            }
        }
        .contextMenu(forSelectionType: UUID.self) { ids in
            hostMenu(ids)
        } primaryAction: { ids in
            connect(ids)
        }
        .overlay {
            if hosts.isEmpty {
                if model.vault.hosts.isEmpty {
                    ContentUnavailableView {
                        Label("No Hosts", systemImage: "server.rack")
                    } description: {
                        Text("Add a server to connect to it over SSH.")
                    } actions: {
                        Button("New Host") { newHost(in: sidebar?.groupID) }
                    }
                } else {
                    ContentUnavailableView.search
                }
            }
        }
        .searchable(text: $query, placement: .toolbar, prompt: "Search hosts")
        .searchFocused($searchFocused)
        .navigationTitle(sidebarTitle)
        .toolbar {
            ToolbarItemGroup {
                Button { connect(selectedHosts) } label: { Label("Connect", systemImage: "play.fill") }
                    .disabled(selectedHosts.isEmpty)
                    .help("Connect to the selected hosts")
                Menu {
                    Button("New Host") { newHost(in: sidebar?.groupID) }
                    Button("New Group") { model.groupDraft = .init(group: HostGroup(label: "", parentID: sidebar?.groupID), isNew: true) }
                } label: {
                    Label("Add", systemImage: "plus")
                }
            }
        }
    }

    private var sidebarTitle: String {
        guard let id = sidebar?.groupID else { return "All Hosts" }
        return model.vault.ancestors(of: id).reversed().map(\.label).joined(separator: " / ")
    }

    @ViewBuilder
    private func hostMenu(_ ids: Set<UUID>) -> some View {
        let selected = model.vault.hosts.filter { ids.contains($0.id) }
        if !selected.isEmpty {
            Button(selected.count == 1 ? "Connect" : "Connect to \(selected.count) Hosts") { connect(ids) }
            if let host = selected.first, selected.count == 1 {
                Divider()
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
}

private struct HostRow: View {
    let host: Host
    let resolved: ResolvedConnection

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: "terminal.fill")
                .foregroundStyle(.white)
                .frame(width: 30, height: 30)
                .background(Color.accentColor.gradient, in: RoundedRectangle(cornerRadius: 7))
            VStack(alignment: .leading, spacing: 2) {
                Text(host.label.isEmpty ? host.address : host.label).font(.headline)
                Text(subtitle).font(.callout).foregroundStyle(.secondary)
            }
            Spacer()
            ForEach(host.tags, id: \.self) { tag in
                Text(tag)
                    .font(.caption)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(.quaternary, in: Capsule())
            }
        }
        .padding(.vertical, 3)
    }

    private var subtitle: String {
        let user = resolved.username.map { "\($0)@" } ?? ""
        let port = resolved.port == VaultData.defaultPort ? "" : ":\(resolved.port)"
        return "ssh · \(user)\(resolved.address)\(port)"
    }
}
