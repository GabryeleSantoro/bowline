import BowlineCore
import SwiftUI

/// ⌘K: tabs, hosts and actions. ⌘J: tabs only. ↑↓ pick, Return runs, Escape closes.
struct CommandPalette: View {
    @Environment(AppModel.self) private var model
    let scope: PaletteScope
    @State private var query = ""
    @State private var index = 0
    @FocusState private var focused: Bool

    private struct Item: Identifiable {
        let id: String
        let title: String
        var subtitle = ""
        let icon: String
        let run: () -> Void
    }

    private var items: [Item] {
        let q = query.trimmingCharacters(in: .whitespaces)
        func matches(_ item: Item) -> Bool { q.isEmpty || item.title.localizedCaseInsensitiveContains(q) }
        let tabs = model.tabs.map { tab in
            Item(id: "tab-\(tab.id)", title: model.title(of: tab), subtitle: "Tab", icon: "rectangle.on.rectangle") {
                model.selection = .tab(tab.id)
            }
        }.filter(matches)
        guard scope == .all else { return tabs }
        let hosts = model.vault.hosts(inGroup: nil, query: q, tags: [])
            .sorted { $0.displayName.localizedStandardCompare($1.displayName) == .orderedAscending }
            .map { host in
                Item(id: "host-\(host.id)", title: host.displayName, subtitle: model.sshCommand(for: host), icon: "server.rack") {
                    model.connect(host)
                }
            }
        // Snippets type into the focused pane, so they only show while a terminal tab is selected.
        let snippets = model.focusedPane == nil ? [] : model.vault.snippets.map { snippet in
            Item(id: "snippet-\(snippet.id)", title: snippet.displayName,
                 subtitle: snippet.text.split(whereSeparator: \.isNewline).first.map(String.init) ?? "", icon: "text.append") {
                model.send(snippet, run: true)
            }
        }.filter(matches)
        let workspaces = model.vault.workspaces.map { w in
            Item(id: "workspace-\(w.id)", title: w.name, subtitle: "Workspace · \(w.panes.count) panes", icon: "square.grid.2x2") {
                model.openWorkspace(w)
            }
        }.filter(matches)
        var actions = [
            Item(id: "local", title: "Local Terminal", icon: "apple.terminal") { model.openLocalTerminal() },
            Item(id: "sftp", title: "SFTP", icon: "folder") { model.selection = .sftp },
            Item(id: "ai", title: "AI", icon: "sparkles") { model.selection = .ai },
            Item(id: "logs", title: "Session Logs", icon: "text.document") { model.selection = .logs },
            Item(id: "serial", title: "Serial Connection…", icon: "cable.connector") { model.showSerial = true },
            Item(id: "new-host", title: "New Host…", icon: "plus") {
                model.hostDraft = .init(host: Host(label: "", address: ""), isNew: true)
            },
        ]
        if model.currentTabIndex != nil {
            actions += [
                Item(id: "split-right", title: "Split Right", icon: "rectangle.split.2x1") { model.splitCurrent(.horizontal) },
                Item(id: "split-down", title: "Split Down", icon: "rectangle.split.1x2") { model.splitCurrent(.vertical) },
                Item(id: "save-workspace", title: "Save Workspace…", icon: "square.and.arrow.down") { model.saveCurrentWorkspace() },
                Item(id: "broadcast", title: "Toggle Broadcast Input", icon: "dot.radiowaves.left.and.right") { model.toggleBroadcast() },
            ]
        }
        return hosts + workspaces + snippets + tabs + actions.filter(matches)
    }

    var body: some View {
        let items = items
        ZStack(alignment: .top) {
            Color.black.opacity(0.001).onTapGesture { model.palette = nil }
            VStack(spacing: 0) {
                TextField(scope == .all ? "Connect to a host, switch tab, run an action" : "Go to tab", text: $query)
                    .textFieldStyle(.plain)
                    .font(.title3)
                    .padding(14)
                    .focused($focused)
                    .onSubmit { if items.indices.contains(index) { run(items[index]) } }
                    .onExitCommand { model.palette = nil }
                    .onKeyPress(.upArrow) { index = max(index - 1, 0); return .handled }
                    .onKeyPress(.downArrow) { index = min(index + 1, items.count - 1); return .handled }
                    .onChange(of: query) { index = 0 }
                Divider()
                ScrollViewReader { proxy in
                    ScrollView {
                        LazyVStack(spacing: 2) {
                            ForEach(Array(items.enumerated()), id: \.element.id) { i, item in
                                row(item, selected: i == index).id(item.id).onTapGesture { run(item) }
                            }
                        }
                        .padding(6)
                    }
                    .frame(maxHeight: 320)
                    .fixedSize(horizontal: false, vertical: true)
                    .onChange(of: index) { if items.indices.contains(index) { proxy.scrollTo(items[index].id) } }
                }
                if items.isEmpty {
                    Text("No matches").foregroundStyle(.secondary).padding(14)
                }
            }
            .frame(width: 520)
            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12))
            .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(.separator))
            .shadow(color: .black.opacity(0.3), radius: 24, y: 10)
            .padding(.top, 70)
        }
        .onAppear { focused = true }
    }

    private func row(_ item: Item, selected: Bool) -> some View {
        HStack(spacing: 10) {
            Image(systemName: item.icon).frame(width: 20).foregroundStyle(.secondary)
            Text(item.title).lineLimit(1)
            Spacer(minLength: 8)
            Text(item.subtitle).font(.callout).foregroundStyle(.secondary).lineLimit(1)
        }
        .padding(.horizontal, 10)
        .frame(height: 30)
        .background(RoundedRectangle(cornerRadius: 6).fill(selected ? Color.accentColor.opacity(0.25) : .clear))
        .contentShape(Rectangle())
    }

    private func run(_ item: Item) {
        model.palette = nil
        item.run()
    }
}
