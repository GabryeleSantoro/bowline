import BowlineCore
import SwiftUI

/// Identity/port/username/password/key fields shared by host and group editors. Empty = inherit.
/// An identity picked here fills this level's empty username, password and key.
private struct CredentialFields: View {
    @Environment(AppModel.self) private var model
    @Binding var settings: ConnectionSettings
    let inherited: ResolvedConnection?
    @Binding var portText: String

    private var identity: Identity? {
        settings.identityID.flatMap { id in model.vault.identities.first { $0.id == id } }
    }

    private var identityKey: SSHKey? {
        identity?.keyID.flatMap { id in model.vault.keys.first { $0.id == id } }
    }

    var body: some View {
        if !model.vault.identities.isEmpty || settings.identityID != nil {
            Picker("Identity", selection: $settings.identityID) {
                Text(inherited != nil ? "None (use inherited)" : "None").tag(UUID?.none)
                ForEach(model.vault.identities) { Text($0.label).tag(Optional($0.id)) }
            }
            .onChange(of: settings.identityID) { _, new in
                // Termius behaviour: picking an identity replaces this level's own credentials.
                guard new != nil else { return }
                settings.username = nil
                settings.password = nil
                settings.keyID = nil
            }
        }
        TextField("Port", text: $portText, prompt: Text(inherited.map { "\($0.port) (inherited)" } ?? "22"))
        if !portText.isEmpty, port == nil {
            Text("Port must be 1–65535").font(.caption).foregroundStyle(.red)
        }
        TextField("Username", text: optional(\.username), prompt: Text(usernamePrompt))
        if let u = settings.username, !SSHConfig.isValidUsername(u) {
            Text("Usernames can't contain spaces, quotes, % or #").font(.caption).foregroundStyle(.red)
        }
        SecureField("Password", text: optional(\.password), prompt: Text(passwordPrompt))
        if !model.vault.keys.isEmpty || settings.keyID != nil {
            Picker("Key", selection: $settings.keyID) {
                Text(keyNoneLabel).tag(UUID?.none)
                ForEach(model.vault.keys) { Text($0.label).tag(Optional($0.id)) }
            }
        }
        Picker("Theme", selection: $settings.themeName) {
            Text(inherited?.themeName.map { "\($0) (inherited)" } ?? "App default").tag(String?.none)
            ForEach(TerminalTheme.all) { Text($0.name).tag(Optional($0.name)) }
        }
    }

    private var usernamePrompt: String {
        identity?.username.map { "\($0) (identity)" } ?? inherited?.username.map { "\($0) (inherited)" } ?? "local user"
    }

    private var passwordPrompt: String {
        identity?.password != nil ? "•••• (identity)" : inherited?.password != nil ? "•••• (inherited)" : "optional"
    }

    private var keyNoneLabel: String {
        identityKey.map { "\($0.label) (identity)" } ?? inherited?.key.map { "\($0.label) (inherited)" } ?? "None"
    }

    var port: Int? { Int(portText).flatMap { (1...65535).contains($0) ? $0 : nil } }
    var isValid: Bool { (portText.isEmpty || port != nil) && settings.username.map(SSHConfig.isValidUsername) ?? true }

    private func optional(_ key: WritableKeyPath<ConnectionSettings, String?>) -> Binding<String> {
        Binding(get: { settings[keyPath: key] ?? "" }, set: { settings[keyPath: key] = $0.isEmpty ? nil : $0 })
    }
}

private struct SheetTitle: View {
    let title: String
    let subtitle: String?

    init(_ title: String, subtitle: String?) {
        self.title = title
        self.subtitle = subtitle
    }

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text(title).font(.title3.weight(.semibold))
            if let subtitle { Text(subtitle).foregroundStyle(.secondary).lineLimit(1) }
            Spacer()
        }
        .padding(.horizontal, 20)
        .padding(.top, 18)
    }
}

private func groupChoices(_ vault: VaultData, excluding: Set<UUID> = []) -> [(id: UUID, name: String)] {
    vault.groups
        .filter { !excluding.contains($0.id) }
        .map { g in (g.id, vault.ancestors(of: g.id).reversed().map(\.label).joined(separator: " / ")) }
        .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
}

struct HostEditor: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    let draft: HostDraft
    @State private var host: Host
    @State private var portText: String
    @State private var tagsText: String

    init(draft: HostDraft) {
        self.draft = draft
        _host = State(initialValue: draft.host)
        _portText = State(initialValue: draft.host.settings.port.map(String.init) ?? "")
        _tagsText = State(initialValue: draft.host.tags.joined(separator: ", "))
    }

    /// What this host would get from its groups if it set nothing itself.
    private var inherited: ResolvedConnection {
        var bare = host
        bare.settings = .init()
        return model.vault.resolve(bare)
    }

    private var addressValid: Bool { SSHConfig.isValidAddress(host.address) }

    var body: some View {
        let fields = CredentialFields(settings: $host.settings, inherited: inherited, portText: $portText)
        VStack(spacing: 0) {
            SheetTitle(draft.isNew ? "New host" : "Edit host", subtitle: draft.isNew ? nil : draft.host.displayName)
            Form {
                Section {
                    TextField("Address", text: $host.address, prompt: Text("hostname or IP"))
                    if !host.address.isEmpty, !addressValid {
                        Text("Not a valid hostname or IP address").font(.caption).foregroundStyle(.red)
                    }
                    TextField("Label", text: $host.label, prompt: Text(host.address.isEmpty ? "My server" : host.address))
                    Picker("Group", selection: $host.groupID) {
                        Text("None").tag(UUID?.none)
                        ForEach(groupChoices(model.vault), id: \.id) { Text($0.name).tag(Optional($0.id)) }
                    }
                    TextField("Tags", text: $tagsText, prompt: Text("comma separated"))
                }
                Section("Connection") { fields }
            }
            .formStyle(.grouped)
            HStack {
                Spacer()
                Button("Cancel", role: .cancel) { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button(draft.isNew ? "Add Host" : "Save") {
                    host.settings.port = fields.port
                    host.address = host.address.trimmingCharacters(in: .whitespaces)
                    host.tags = tagsText.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
                    model.upsert(host)
                    dismiss()
                }
                .keyboardShortcut(.defaultAction)
                .disabled(!addressValid || !fields.isValid)
            }
            .padding()
        }
        .frame(width: 460)
    }
}

struct GroupEditor: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    let draft: GroupDraft
    @State private var group: HostGroup
    @State private var portText: String

    init(draft: GroupDraft) {
        self.draft = draft
        _group = State(initialValue: draft.group)
        _portText = State(initialValue: draft.group.settings.port.map(String.init) ?? "")
    }

    var body: some View {
        let fields = CredentialFields(settings: $group.settings, inherited: nil, portText: $portText)
        VStack(spacing: 0) {
            SheetTitle(draft.isNew ? "New group" : "Edit group", subtitle: draft.isNew ? nil : draft.group.label)
            Form {
                Section {
                    TextField("Name", text: $group.label, prompt: Text("Production"))
                    Picker("Parent Group", selection: $group.parentID) {
                        Text("None").tag(UUID?.none)
                        // A group can't move under itself or its own subgroups (no cycles).
                        ForEach(groupChoices(model.vault, excluding: model.vault.descendantIDs(of: group.id)), id: \.id) {
                            Text($0.name).tag(Optional($0.id))
                        }
                    }
                }
                Section {
                    fields
                } header: {
                    Text("Defaults for hosts in this group")
                }
            }
            .formStyle(.grouped)
            HStack {
                Spacer()
                Button("Cancel", role: .cancel) { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button(draft.isNew ? "Add Group" : "Save") {
                    group.settings.port = fields.port
                    group.label = group.label.trimmingCharacters(in: .whitespaces)
                    model.upsert(group)
                    dismiss()
                }
                .keyboardShortcut(.defaultAction)
                .disabled(group.label.trimmingCharacters(in: .whitespaces).isEmpty || !fields.isValid)
            }
            .padding()
        }
        .frame(width: 460)
    }
}
