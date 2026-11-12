import AppKit
import BowlineCore
import SwiftUI

struct ForwardDraft: Identifiable {
    let id = UUID()
    var rule: PortForward
    var isNew: Bool
}

extension PortForward.Kind {
    var title: String {
        switch self {
        case .local: "Local"
        case .remote: "Remote"
        case .dynamic: "Dynamic"
        }
    }
}

/// Vault → Port Forwarding: the rules with their live status. Double-click starts or stops.
struct ForwardsView: View {
    @Environment(AppModel.self) private var model
    @State private var selection: Set<UUID> = []
    @State private var draft: ForwardDraft?
    @State private var pendingDelete: Set<UUID> = []

    private var rules: [PortForward] {
        model.vault.forwards.sorted { $0.displayName.localizedStandardCompare($1.displayName) == .orderedAscending }
    }

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider()
            List(selection: $selection) {
                ForEach(rules) { rule in
                    ForwardRow(rule: rule, run: model.forwardRuns[rule.id]).tag(rule.id)
                }
            }
            .listStyle(.inset)
            .contextMenu(forSelectionType: UUID.self) { ids in
                menu(ids)
            } primaryAction: { ids in
                toggle(ids)
            }
            .overlay {
                if rules.isEmpty {
                    ContentUnavailableView {
                        Label("No port forwards", systemImage: "arrow.left.arrow.right")
                    } description: {
                        Text("Reach a service behind a server (Local), share one from this Mac (Remote), or browse through the server with a SOCKS proxy (Dynamic).")
                    } actions: {
                        Button("New Rule", action: newRule)
                            .buttonStyle(.borderedProminent)
                            .controlSize(.large)
                    }
                }
            }
        }
        .sheet(item: $draft) { ForwardEditor(draft: $0) }
        .confirmationDialog(pendingDelete.count == 1 ? "Delete this rule?" : "Delete \(pendingDelete.count) rules?",
                            isPresented: Binding(get: { !pendingDelete.isEmpty }, set: { if !$0 { pendingDelete = [] } })) {
            Button("Delete", role: .destructive) {
                model.deleteForwards(pendingDelete)
                selection.subtract(pendingDelete)
                pendingDelete = []
            }
        } message: {
            Text("Running forwards stop.")
        }
    }

    private var header: some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 1) {
                Text("Port Forwarding").font(.title3.weight(.semibold))
                Text(countText).font(.caption).foregroundStyle(.secondary).monospacedDigit()
            }
            Spacer(minLength: 12)
            Button(action: newRule) { Label("New Rule", systemImage: "plus") }
                .fixedSize()
        }
        .padding(.horizontal, 16)
        .frame(height: 54)
    }

    private var countText: String {
        let total = rules.count, active = model.activeForwardCount
        return (total == 1 ? "1 rule" : "\(total) rules") + (active == 0 ? "" : " · \(active) on")
    }

    @ViewBuilder
    private func menu(_ ids: Set<UUID>) -> some View {
        let selected = rules.filter { ids.contains($0.id) }
        let off = selected.filter { model.forwardRuns[$0.id]?.state.isActive != true }
        let on = selected.count - off.count
        if !selected.isEmpty {
            if !off.isEmpty {
                Button(off.count == 1 ? "Start" : "Start \(off.count) Rules") { off.forEach(model.startForward) }
            }
            if on > 0 {
                Button(on == 1 ? "Stop" : "Stop \(on) Rules") { ids.forEach(model.stopForward) }
            }
            if let rule = selected.first, selected.count == 1 {
                Divider()
                Button("Edit…") { draft = .init(rule: rule, isNew: false) }
                Button("Duplicate") { model.duplicate(rule) }
                if let command = model.forwardCommand(rule) {
                    Button("Copy Command") {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(command, forType: .string)
                    }
                }
            }
            Divider()
            Button("Delete…", role: .destructive) { pendingDelete = ids }
        }
    }

    /// Double-click: starts the stopped ones; if all were running, stops them.
    private func toggle(_ ids: Set<UUID>) {
        let selected = rules.filter { ids.contains($0.id) }
        let off = selected.filter { model.forwardRuns[$0.id]?.state.isActive != true }
        if off.isEmpty { ids.forEach(model.stopForward) } else { off.forEach(model.startForward) }
    }

    private func newRule() {
        draft = .init(rule: PortForward(bindPort: 0, destinationHost: "localhost"), isNew: true)
    }
}

private struct ForwardRow: View {
    @Environment(AppModel.self) private var model
    let rule: PortForward
    let run: ForwardRun?

    var body: some View {
        let state = run?.state
        HStack(spacing: 12) {
            Text(rule.kind.title.prefix(1))
                .font(.system(size: 13, weight: .bold, design: .monospaced))
                .foregroundStyle(Color.accentColor)
                .frame(width: 32, height: 32)
                .background(Color.accentColor.opacity(0.14), in: RoundedRectangle(cornerRadius: 8))
                .help(rule.kind.title)
            VStack(alignment: .leading, spacing: 2) {
                Text(rule.displayName).font(.body.weight(.medium)).lineLimit(1)
                Text(model.forwardCommand(rule) ?? "No host: edit the rule to pick one")
                    .font(.system(.callout, design: .monospaced))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                switch state {
                case let .failed(reason):
                    Text(reason).font(.caption).foregroundStyle(.red).lineLimit(2)
                case let .retrying(at):
                    Text("Connection lost. Retrying in \(Text(at, style: .timer))").font(.caption).foregroundStyle(.secondary)
                        .monospacedDigit()
                default:
                    EmptyView()
                }
            }
            Spacer(minLength: 8)
            if rule.autoStart {
                Image(systemName: "bolt.fill").foregroundStyle(.secondary).help("Starts when Bowline opens")
            }
            Circle().fill(color(state)).frame(width: 8, height: 8).help(status(state))
            Button(state?.isActive == true ? "Stop" : "Start") { model.toggleForward(rule) }
                .controlSize(.small)
        }
        .padding(.vertical, 4)
        .contentShape(Rectangle())
    }

    private func color(_ state: ForwardRun.State?) -> Color {
        switch state {
        case nil: .secondary.opacity(0.4)
        case .connecting, .retrying: .yellow
        case .running: .green
        case .failed: .red
        }
    }

    private func status(_ state: ForwardRun.State?) -> String {
        switch state {
        case nil: "Stopped"
        case .connecting: "Connecting…"
        case .running: "Forwarding"
        case .retrying: "Reconnecting"
        case .failed: "Failed"
        }
    }
}

struct ForwardEditor: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    let draft: ForwardDraft
    @State private var rule: PortForward
    @State private var bindAddress: String
    @State private var bindPort: String
    @State private var destinationPort: String

    init(draft: ForwardDraft) {
        self.draft = draft
        _rule = State(initialValue: draft.rule)
        _bindAddress = State(initialValue: draft.rule.bindAddress ?? "")
        _bindPort = State(initialValue: draft.rule.bindPort == 0 ? "" : String(draft.rule.bindPort))
        _destinationPort = State(initialValue: draft.rule.destinationPort == 0 ? "" : String(draft.rule.destinationPort))
    }

    /// Hosts a tunnel can go through: anything that signs in with SSH (Mosh hosts do too).
    private var hosts: [Host] {
        model.vault.hosts.filter { model.vault.resolve($0).transport != .telnet }
            .sorted { $0.displayName.localizedStandardCompare($1.displayName) == .orderedAscending }
    }

    /// The rule as it would be saved.
    private var candidate: PortForward {
        var r = rule
        r.label = r.label.trimmingCharacters(in: .whitespaces)
        let address = bindAddress.trimmingCharacters(in: .whitespaces)
        r.bindAddress = address.isEmpty ? nil : address
        r.bindPort = Int(bindPort) ?? 0
        r.destinationHost = r.destinationHost.trimmingCharacters(in: .whitespaces)
        r.destinationPort = Int(destinationPort) ?? 0
        return r
    }

    private var valid: Bool { candidate.hostID != nil && (try? candidate.argument()) != nil }

    var body: some View {
        let c = candidate
        VStack(spacing: 0) {
            SheetTitle(draft.isNew ? "New port forward" : "Edit port forward", subtitle: draft.isNew ? nil : draft.rule.displayName)
            Form {
                Section {
                    Picker("Type", selection: $rule.kind) {
                        ForEach(PortForward.Kind.allCases, id: \.self) { Text($0.title).tag($0) }
                    }
                    .pickerStyle(.segmented)
                    Text(explanation).font(.caption).foregroundStyle(.secondary)
                    TextField("Label", text: $rule.label, prompt: Text(c.displayName))
                    Picker("Through host", selection: $rule.hostID) {
                        Text("Choose…").tag(UUID?.none)
                        ForEach(hosts) { Text($0.displayName).tag(Optional($0.id)) }
                    }
                }
                Section(rule.kind == .remote ? "Listen on the server" : "Listen on this Mac") {
                    TextField("Address", text: $bindAddress, prompt: Text("localhost"))
                    if let a = c.bindAddress, !SSHConfig.isValidAddress(a) {
                        Text("Not a valid hostname or IP address").font(.caption).foregroundStyle(.red)
                    } else if rule.kind == .remote, c.bindAddress != nil {
                        Text("The server uses this address only if its sshd allows GatewayPorts.").font(.caption).foregroundStyle(.secondary)
                    }
                    TextField("Port", text: $bindPort, prompt: Text(rule.kind == .dynamic ? "1080" : "8080"))
                    if !bindPort.isEmpty, !(1...65535).contains(c.bindPort) {
                        Text("Port must be 1–65535").font(.caption).foregroundStyle(.red)
                    }
                }
                if rule.kind != .dynamic {
                    Section(rule.kind == .local ? "Destination, as the server sees it" : "Destination, as this Mac sees it") {
                        TextField("Host", text: $rule.destinationHost, prompt: Text("localhost"))
                        if !c.destinationHost.isEmpty, !SSHConfig.isValidAddress(c.destinationHost) {
                            Text("Not a valid hostname or IP address").font(.caption).foregroundStyle(.red)
                        }
                        TextField("Port", text: $destinationPort, prompt: Text("80"))
                        if !destinationPort.isEmpty, !(1...65535).contains(c.destinationPort) {
                            Text("Port must be 1–65535").font(.caption).foregroundStyle(.red)
                        }
                    }
                }
                Section {
                    Toggle("Start when Bowline opens", isOn: $rule.autoStart)
                    if let command = model.forwardCommand(c) {
                        Text(command)
                            .font(.system(.callout, design: .monospaced))
                            .foregroundStyle(.secondary)
                            .textSelection(.enabled)
                    }
                }
            }
            .formStyle(.grouped)
            HStack {
                Spacer()
                Button("Cancel", role: .cancel) { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button(draft.isNew ? "Add Rule" : "Save") {
                    model.upsert(c)
                    dismiss()
                }
                .keyboardShortcut(.defaultAction)
                .disabled(!valid)
            }
            .padding()
        }
        .frame(width: 460)
    }

    private var explanation: String {
        switch rule.kind {
        case .local: "Connections to a port on this Mac go through the server to the destination."
        case .remote: "Connections to a port on the server come back through this Mac to the destination."
        case .dynamic: "A SOCKS proxy on this Mac: apps set to use it reach the network through the server."
        }
    }
}
