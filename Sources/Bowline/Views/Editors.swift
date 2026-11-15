import BowlineCore
import SwiftUI

/// Identity/port/username/password/key fields shared by host and group editors. Empty = inherit.
/// An identity picked here fills this level's empty username, password and key.
private struct CredentialFields: View {
    @Environment(AppModel.self) private var model
    @Binding var settings: ConnectionSettings
    let inherited: ResolvedConnection?
    @Binding var portText: String
    /// The port used when the field is empty (inherited, or the protocol's default).
    let defaultPort: Int
    /// The host being edited, which can't be its own jump hop.
    var hostID: UUID?
    /// Which credential field to show; `nil` = derive from what's set (both when unset or mixed).
    @State private var method: AuthMethod?

    private enum AuthMethod: String, CaseIterable { case any = "Any", password = "Password", key = "Key" }

    private var authMethod: AuthMethod {
        method ?? (settings.keyID != nil && settings.password == nil ? .key
            : settings.password != nil && settings.keyID == nil ? .password : .any)
    }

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
        Picker("Protocol", selection: $settings.transport) {
            Text(inherited.map { "\($0.transport.title) (inherited)" } ?? "SSH").tag(Transport?.none)
            ForEach(Transport.allCases, id: \.self) { Text($0.title).tag(Optional($0)) }
        }
        if transport == .telnet {
            Text("Telnet sends everything unencrypted, passwords included.").font(.caption).foregroundStyle(.orange)
        } else if transport == .mosh, Launch.moshPath == nil {
            Text("Mosh isn't installed (brew install mosh).").font(.caption).foregroundStyle(.orange)
        }
        TextField("Port", text: $portText, prompt: Text("\(defaultPort)"))
        if !portText.isEmpty, port == nil {
            Text("Port must be 1–65535").font(.caption).foregroundStyle(.red)
        }
        TextField("Username", text: optional(\.username), prompt: Text(usernamePrompt))
        if let u = settings.username, !SSHConfig.isValidUsername(u) {
            Text("Usernames can't contain spaces, quotes, % or #").font(.caption).foregroundStyle(.red)
        }
        if transport == .ssh {
            Picker("Authentication", selection: Binding(get: { authMethod }, set: { m in
                method = m
                if m == .password { settings.keyID = nil } else if m == .key { settings.password = nil }
            })) {
                ForEach(AuthMethod.allCases, id: \.self) { Text($0.rawValue).tag($0) }
            }
            .pickerStyle(.segmented)
        }
        if authMethod != .key || transport != .ssh {
            SecureField("Password", text: optional(\.password), prompt: Text(passwordPrompt))
        }
        if authMethod != .password, transport == .ssh, !model.vault.keys.isEmpty || settings.keyID != nil {
            Picker("Key", selection: $settings.keyID) {
                Text(keyNoneLabel).tag(UUID?.none)
                ForEach(model.vault.keys) { Text($0.label).tag(Optional($0.id)) }
            }
        }
        if transport == .ssh {
            LabeledContent("Jump hosts") {
                Menu(jumpSummary) {
                    ForEach(jumpCandidates) { host in
                        Button(host.displayName) { settings.jumpHostIDs = (settings.jumpHostIDs ?? []) + [host.id] }
                    }
                    Divider()
                    if settings.jumpHostIDs?.isEmpty == false {
                        Button("Remove Last Hop") {
                            settings.jumpHostIDs?.removeLast()
                            if settings.jumpHostIDs == [] { settings.jumpHostIDs = nil }
                        }
                    }
                    if inherited?.jumps.isEmpty == false, settings.jumpHostIDs != [] {
                        Button("Connect Directly") { settings.jumpHostIDs = [] }
                    }
                    if settings.jumpHostIDs != nil, inherited?.jumps.isEmpty == false {
                        Button("Use Inherited Chain") { settings.jumpHostIDs = nil }
                    }
                }
                .fixedSize()
            }
            TextField("Proxy", text: optional(\.proxy), prompt: Text(inherited?.proxy.map { "\($0) (inherited)" } ?? "socks5://host:1080 or http://host:3128"))
            if let proxy = settings.proxy, !SSHConfig.isValidProxy(proxy) {
                Text("Use socks5://, socks4:// or http:// with a host and port, no username or password").font(.caption).foregroundStyle(.red)
            }
            Picker("Agent forwarding", selection: $settings.forwardAgent) {
                Text(inherited.map { "\($0.forwardAgent ? "On" : "Off") (inherited)" } ?? "Off").tag(Bool?.none)
                Text("On").tag(Optional(true))
                Text("Off").tag(Optional(false))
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

    private var transport: Transport { settings.transport ?? inherited?.transport ?? .ssh }

    private var jumpCandidates: [Host] {
        model.vault.hosts.filter { $0.id != hostID && !(settings.jumpHostIDs ?? []).contains($0.id) }
            .sorted { $0.displayName.localizedStandardCompare($1.displayName) == .orderedAscending }
    }

    private var jumpSummary: String {
        func names(_ ids: [UUID]) -> String {
            let found = ids.compactMap { id in model.vault.hosts.first { $0.id == id }?.displayName }
            return found.isEmpty ? "None" : found.joined(separator: " → ") // deleted hops are skipped, as on connect
        }
        if let own = settings.jumpHostIDs { return own.isEmpty ? "None (direct)" : names(own) }
        if let hops = inherited?.jumps, !hops.isEmpty { return names(hops.map(\.hostID)) + " (inherited)" }
        return "None"
    }

    var port: Int? { Int(portText).flatMap { (1...65535).contains($0) ? $0 : nil } }
    var isValid: Bool {
        (portText.isEmpty || port != nil) && settings.username.map(SSHConfig.isValidUsername) ?? true
            && settings.proxy.map(SSHConfig.isValidProxy) ?? true
    }

    private func optional(_ key: WritableKeyPath<ConnectionSettings, String?>) -> Binding<String> {
        Binding(get: { settings[keyPath: key] ?? "" }, set: { settings[keyPath: key] = $0.isEmpty ? nil : $0 })
    }
}

struct SheetTitle: View {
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

    /// The port an empty Port field resolves to: a group's port, else the protocol's default.
    private var defaultPort: Int {
        var portless = host
        portless.settings.port = nil
        return model.vault.resolve(portless).port
    }

    var body: some View {
        let fields = CredentialFields(settings: $host.settings, inherited: inherited, portText: $portText,
                                      defaultPort: defaultPort, hostID: host.id)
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
        let fields = CredentialFields(settings: $group.settings, inherited: nil, portText: $portText,
                                      defaultPort: group.settings.transport == .telnet ? VaultData.telnetPort : VaultData.defaultPort)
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

extension Transport {
    var title: String {
        switch self {
        case .ssh: "SSH"
        case .mosh: "Mosh"
        case .telnet: "Telnet"
        }
    }
}

/// ⌥⌘S. Not saved to the vault; the last settings are reused while the app runs.
struct SerialSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var config: SerialConfig
    private let ports = SerialConfig.ports()

    init(last: SerialConfig?) {
        var config = last ?? SerialConfig(path: "")
        if !ports.contains(config.path) { config.path = ports.first { !$0.contains("Bluetooth") } ?? ports.first ?? "" }
        _config = State(initialValue: config)
    }

    var body: some View {
        VStack(spacing: 0) {
            SheetTitle("Serial connection", subtitle: nil)
            Form {
                Picker("Port", selection: $config.path) {
                    if ports.isEmpty { Text("No serial ports found").tag("") }
                    ForEach(ports, id: \.self) { Text($0).tag($0) }
                }
                Picker("Baud rate", selection: $config.baud) {
                    ForEach([300, 1200, 2400, 4800, 9600, 19_200, 38_400, 57_600, 115_200, 230_400, 460_800, 921_600], id: \.self) {
                        Text(String($0)).tag($0)
                    }
                }
                Picker("Data bits", selection: $config.dataBits) {
                    ForEach(5...8, id: \.self) { Text(String($0)).tag($0) }
                }
                Picker("Parity", selection: $config.parity) {
                    ForEach(SerialConfig.Parity.allCases, id: \.self) { Text($0.rawValue.capitalized).tag($0) }
                }
                Picker("Stop bits", selection: $config.stopBits) {
                    Text("1").tag(1)
                    Text("2").tag(2)
                }
                Picker("Flow control", selection: $config.flow) {
                    Text("None").tag(SerialConfig.Flow.none)
                    Text("RTS/CTS").tag(SerialConfig.Flow.hardware)
                    Text("XON/XOFF").tag(SerialConfig.Flow.software)
                }
            }
            .formStyle(.grouped)
            HStack {
                Spacer()
                Button("Cancel", role: .cancel) { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button("Connect") {
                    model.openSerial(config)
                    dismiss()
                }
                .keyboardShortcut(.defaultAction)
                .disabled(!ports.contains(config.path))
            }
            .padding()
        }
        .frame(width: 420)
    }
}
