import BowlineCore
import SwiftUI

/// The two import sources, for the File menu, the New Host menu and the empty state.
struct ImportMenuItems: View {
    let model: AppModel

    var body: some View {
        Button("From ~/.ssh…") { model.importFromSSHFolder() }
        Button("From File…") { model.importFromFile() }
    }
}

/// Pick which of the hosts found in a file to add to the vault.
struct ImportSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    let draft: ImportDraft
    @State private var selected: Set<UUID> = []
    /// Hosts the vault already has. Fixed when the sheet opens.
    @State private var existing: Set<UUID> = []
    @State private var keys = true
    @State private var knownHosts = true
    @State private var showSkipped = false
    @State private var busy = false
    @State private var problems: [String]?

    private var hosts: [ImportedHost] { draft.preview.hosts }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            SheetTitle("Import hosts", subtitle: "from \(draft.source)")
            if let problems { report(problems) } else { picker }
        }
        .frame(width: 600, height: 480)
        .interactiveDismissDisabled(busy)
        .onAppear {
            existing = Set(hosts.filter { model.vault.existingHost(like: $0) != nil }.map(\.id))
            selected = Set(hosts.map(\.id)).subtracting(existing)
        }
    }

    // MARK: Picker

    @ViewBuilder
    private var picker: some View {
        HStack {
            Text("\(selected.count) of \(hosts.count) selected").foregroundStyle(.secondary).monospacedDigit()
            Spacer()
            Button("Select All") { selected = Set(hosts.map(\.id)) }
            Button("Select None") { selected = [] }
        }
        .controlSize(.small)
        .padding(.horizontal, 20)
        .padding(.vertical, 10)
        Divider()
        List(hosts) { host in
            Toggle(isOn: Binding(get: { selected.contains(host.id) },
                                 set: { if $0 { selected.insert(host.id) } else { selected.remove(host.id) } })) { row(host) }
                .toggleStyle(.checkbox)
        }
        .listStyle(.inset)
        Divider()
        VStack(alignment: .leading, spacing: 8) {
            if !draft.preview.skipped.isEmpty {
                DisclosureGroup(isExpanded: $showSkipped) {
                    ScrollView {
                        VStack(alignment: .leading, spacing: 2) {
                            ForEach(Array(draft.preview.skipped.enumerated()), id: \.offset) { _, item in
                                Text("\(item.name): \(item.reason)").textSelection(.enabled)
                            }
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .frame(maxHeight: 80)
                } label: {
                    let n = draft.preview.skipped.count
                    Text("\(n) \(n == 1 ? "entry" : "entries") can't be imported")
                }
                .foregroundStyle(.secondary)
            }
            if draft.isSSHFolder {
                HStack(spacing: 20) {
                    Toggle("Import the keys these hosts use", isOn: $keys)
                    Toggle("Copy known hosts", isOn: $knownHosts)
                }
            }
            if hosts.contains(where: { $0.password != nil }) {
                Label("This file contains passwords in plain text. Delete it when you're done.", systemImage: "exclamationmark.triangle")
                    .foregroundStyle(.orange)
            }
            HStack {
                if busy { ProgressView().controlSize(.small) }
                Spacer()
                Button("Cancel", role: .cancel) { dismiss() }
                    .keyboardShortcut(.cancelAction)
                    .disabled(busy)
                let count = model.vault.additions(draft.preview, selected: selected).count
                Button(count == 1 ? "Import 1 Host" : "Import \(count) Hosts", action: submit)
                    .keyboardShortcut(.defaultAction)
                    .disabled(count == 0 || busy)
                    .help("Includes jump hosts the selected hosts need")
            }
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 14)
    }

    private func row(_ host: ImportedHost) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 8) {
                Text(host.label).fontWeight(.medium)
                if existing.contains(host.id) { Text("Already in vault").font(.caption).foregroundStyle(.secondary) }
            }
            Text(details(host)).font(.callout).foregroundStyle(.secondary)
            if !host.notes.isEmpty {
                Label(host.notes.joined(separator: " · "), systemImage: "exclamationmark.triangle")
                    .font(.caption)
                    .foregroundStyle(.orange)
                    .help(host.notes.joined(separator: "\n"))
            }
        }
        .lineLimit(1)
        .padding(.leading, 4)
    }

    private func details(_ host: ImportedHost) -> String {
        var parts = [(host.username.map { "\($0)@" } ?? "") + host.address + (host.port.map { ":\($0)" } ?? "")]
        if let transport = host.transport, transport != .ssh { parts.append(transport.rawValue) }
        if !host.groupPath.isEmpty { parts.append(host.groupPath.joined(separator: " / ")) }
        let hops = host.jumps.compactMap { id in hosts.first { $0.id == id }?.label }
        if !hops.isEmpty { parts.append("via " + hops.joined(separator: " → ")) }
        if !host.forwards.isEmpty { parts.append(host.forwards.count == 1 ? "1 forward" : "\(host.forwards.count) forwards") }
        return parts.joined(separator: " · ")
    }

    private func submit() {
        busy = true
        Task {
            let found = await model.commit(draft, selected: selected, keys: draft.isSSHFolder && keys,
                                           knownHosts: draft.isSSHFolder && knownHosts)
            busy = false
            if found.isEmpty { dismiss() } else { problems = found }
        }
    }

    // MARK: Report

    @ViewBuilder
    private func report(_ problems: [String]) -> some View {
        Text("The hosts were imported, but not everything they use:")
            .padding(.horizontal, 20)
            .padding(.vertical, 12)
        List(problems, id: \.self) { Text($0).textSelection(.enabled) }
        HStack {
            Spacer()
            Button("Done") { dismiss() }.keyboardShortcut(.defaultAction)
        }
        .padding()
    }
}
