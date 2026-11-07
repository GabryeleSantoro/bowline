import AppKit
import BowlineCore
import SwiftUI

/// Bowline's own known_hosts file (ssh writes to it when a host key is trusted).
struct KnownHostsView: View {
    @Environment(AppModel.self) private var model
    @State private var entries: [KnownHostEntry] = []
    @State private var selection: Set<Int> = []
    @State private var notice: String?

    var body: some View {
        VStack(spacing: 0) {
            ScreenHeader(title: "Known Hosts", subtitle: entries.count == 1 ? "1 trusted key" : "\(entries.count) trusted keys") {
                Button { reload() } label: { Image(systemName: "arrow.clockwise") }
                    .help("Refresh")
                Button("Import from ~/.ssh") { importSystem() }
                    .help("Copy entries from ~/.ssh/known_hosts")
            }
            Divider()
            List(selection: $selection) {
                ForEach(entries) { entry in
                    KnownHostRow(entry: entry).tag(entry.id)
                }
            }
            .listStyle(.inset)
            .contextMenu(forSelectionType: Int.self) { ids in
                let chosen = entries.filter { ids.contains($0.id) }
                if let entry = chosen.first, chosen.count == 1 {
                    Button("New Host from Entry") { if let target = entry.target { newHost(target) } }
                        .disabled(entry.target == nil)
                    Button("Copy Fingerprint") {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(entry.fingerprint ?? "", forType: .string)
                    }
                    Divider()
                }
                if !chosen.isEmpty {
                    Button(chosen.count == 1 ? "Delete" : "Delete \(chosen.count) Entries", role: .destructive) { delete(chosen) }
                }
            }
            .overlay {
                if entries.isEmpty {
                    ContentUnavailableView {
                        Label("No known hosts", systemImage: "checkmark.shield")
                    } description: {
                        Text("Host keys you trust while connecting appear here.")
                    } actions: {
                        Button("Import from ~/.ssh/known_hosts") { importSystem() }
                    }
                }
            }
        }
        .onAppear(perform: reload)
        .alert("Known Hosts", isPresented: Binding(get: { notice != nil }, set: { if !$0 { notice = nil } })) {
            Button("OK") {}
        } message: {
            Text(notice ?? "")
        }
    }

    private func reload() {
        entries = model.knownHosts()
        selection = selection.filter { id in entries.contains { $0.id == id } }
    }

    private func delete(_ chosen: [KnownHostEntry]) {
        do { try model.removeKnownHosts(chosen) } catch { notice = "Couldn't update the file: \(error.localizedDescription)" }
        reload()
    }

    private func importSystem() {
        do {
            let added = try model.importSystemKnownHosts()
            notice = added == 0 ? "Nothing new in ~/.ssh/known_hosts." : "Imported \(added) \(added == 1 ? "entry" : "entries")."
        } catch {
            notice = "Couldn't read ~/.ssh/known_hosts: \(error.localizedDescription)"
        }
        reload()
    }

    private func newHost(_ target: KnownHostTarget) {
        let settings = ConnectionSettings(port: target.port == VaultData.defaultPort ? nil : target.port)
        model.hostDraft = .init(host: Host(label: "", address: target.address, settings: settings), isNew: true)
    }
}

private struct KnownHostRow: View {
    let entry: KnownHostEntry

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: entry.marker == "@revoked" ? "xmark.shield" : "checkmark.shield")
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(entry.marker == "@revoked" ? Color.red : Color.accentColor)
                .frame(width: 32, height: 32)
                .background((entry.marker == "@revoked" ? Color.red : Color.accentColor).opacity(0.14),
                            in: RoundedRectangle(cornerRadius: 8))
            VStack(alignment: .leading, spacing: 2) {
                Text(entry.isHashed ? "Hashed host name" : entry.hosts)
                    .font(.body.weight(.medium))
                    .foregroundStyle(entry.isHashed ? .secondary : .primary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                Text("\(entry.keyType) · \(entry.fingerprint ?? "unreadable key")")
                    .font(.callout.monospaced())
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            Spacer(minLength: 8)
            if let marker = entry.marker {
                Text(marker.dropFirst())
                    .font(.caption.weight(.medium))
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(Color.primary.opacity(0.07), in: RoundedRectangle(cornerRadius: 4))
            }
        }
        .padding(.vertical, 4)
    }
}
