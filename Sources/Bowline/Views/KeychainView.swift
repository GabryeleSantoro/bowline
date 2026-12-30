import AppKit
import BowlineCore
import SwiftUI
import UniformTypeIdentifiers

/// Title row shared by the keychain screens; same metrics as the hosts header.
struct ScreenHeader<Trailing: View>: View {
    let title: String
    let subtitle: String
    @ViewBuilder let trailing: () -> Trailing

    var body: some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 1) {
                Text(title).font(.title3.weight(.semibold)).lineLimit(1)
                Text(subtitle).font(.caption).foregroundStyle(.secondary).monospacedDigit()
            }
            Spacer(minLength: 12)
            trailing()
        }
        .padding(.horizontal, 16)
        .frame(height: 54)
    }
}

private func copyToPasteboard(_ text: String) {
    NSPasteboard.general.clearContents()
    NSPasteboard.general.setString(text, forType: .string)
}

private func plural(_ n: Int, _ noun: String) -> String { "\(n) \(noun)\(n == 1 ? "" : "s")" }

extension SSHKey {
    var typeName: String {
        switch keyType {
        case "ssh-ed25519": "Ed25519"
        case "ssh-rsa": "RSA"
        case let t where t.hasPrefix("ecdsa-sha2-nistp"): "ECDSA P-" + t.dropFirst("ecdsa-sha2-nistp".count)
        default: keyType
        }
    }

    /// One `authorized_keys` line, labelled.
    var publicKeyLine: String { "\(publicKey) \(label.replacingOccurrences(of: " ", with: "-"))" }
}

// MARK: Keys

struct KeysView: View {
    @Environment(AppModel.self) private var model
    @State private var selection: Set<UUID> = []
    @State private var sheet: KeySheet?
    @State private var pendingDelete: SSHKey?

    enum KeySheet: Identifiable {
        case generate, importKey, edit(SSHKey), export(SSHKey)

        var id: String {
            switch self {
            case .generate: "generate"
            case .importKey: "import"
            case let .edit(k): "edit-\(k.id)"
            case let .export(k): "export-\(k.id)"
            }
        }
    }

    private var keys: [SSHKey] {
        model.vault.keys.sorted { $0.label.localizedStandardCompare($1.label) == .orderedAscending }
    }

    var body: some View {
        VStack(spacing: 0) {
            ScreenHeader(title: "Keys", subtitle: plural(keys.count, "key")) {
                Menu {
                    Button("Generate Key…") { sheet = .generate }
                    Button("Import Key…") { sheet = .importKey }
                    Divider()
                    Button("Copy All Public Keys") { copyToPasteboard(keys.map(\.publicKeyLine).joined(separator: "\n") + "\n") }
                        .disabled(keys.isEmpty)
                } label: {
                    Label("New Key", systemImage: "plus")
                } primaryAction: {
                    sheet = .generate
                }
                .fixedSize()
            }
            Divider()
            List(selection: $selection) {
                ForEach(keys) { key in
                    KeyRow(key: key).tag(key.id)
                }
            }
            .listStyle(.inset)
            .contextMenu(forSelectionType: UUID.self) { ids in
                if let key = keys.first(where: { ids.contains($0.id) }), ids.count == 1 {
                    Button("Edit…") { sheet = .edit(key) }
                    Button("Copy Public Key") { copyToPasteboard(key.publicKeyLine + "\n") }
                    Button("Export to Host…") { sheet = .export(key) }
                        .disabled(model.vault.hosts.isEmpty)
                    Divider()
                    Button("Delete…", role: .destructive) { pendingDelete = key }
                }
            } primaryAction: { ids in
                if let key = keys.first(where: { ids.contains($0.id) }) { sheet = .edit(key) }
            }
            .overlay {
                if keys.isEmpty {
                    ContentUnavailableView {
                        Label("No keys yet", systemImage: "key")
                    } description: {
                        Text("Generate a key or import one. Keys stay in the encrypted vault and reach ssh through Bowline's own agent.")
                    } actions: {
                        HStack {
                            Button("Generate Key") { sheet = .generate }.buttonStyle(.borderedProminent)
                            Button("Import Key") { sheet = .importKey }
                        }
                        .controlSize(.large)
                    }
                }
            }
        }
        .sheet(item: $sheet) { sheet in
            switch sheet {
            case .generate: GenerateKeySheet()
            case .importKey: ImportKeySheet()
            case let .edit(key): KeyEditor(key: key)
            case let .export(key): ExportKeySheet(key: key)
            }
        }
        .confirmationDialog("Delete “\(pendingDelete?.label ?? "")”?",
                            isPresented: Binding(get: { pendingDelete != nil }, set: { if !$0 { pendingDelete = nil } })) {
            Button("Delete", role: .destructive) {
                if let key = pendingDelete { model.deleteKey(key.id) }
                pendingDelete = nil
            }
        } message: {
            Text("The private key is gone for good. Hosts and identities using it fall back to passwords.")
        }
    }
}

private struct KeyRow: View {
    let key: SSHKey

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: "key.fill")
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(Color.accentColor)
                .frame(width: 32, height: 32)
                .background(Color.accentColor.opacity(0.14), in: RoundedRectangle(cornerRadius: 8))
            VStack(alignment: .leading, spacing: 2) {
                Text(key.label).font(.body.weight(.medium)).lineLimit(1)
                Text("\(key.typeName) · \(KeyTool.fingerprint(key.publicKey) ?? "")")
                    .font(.callout.monospaced())
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            Spacer(minLength: 8)
            if key.certificate != nil {
                Text("Certificate")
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

/// Sheet chrome: title, form, and a button row with an inline error and a spinner.
private struct KeySheetFrame<Content: View>: View {
    let title: String
    let action: String
    let canSubmit: Bool
    let busy: Bool
    let error: String?
    let submit: () -> Void
    @ViewBuilder let content: () -> Content
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text(title).font(.title3.weight(.semibold))
                Spacer()
            }
            .padding(.horizontal, 20)
            .padding(.top, 18)
            Form { content() }
                .formStyle(.grouped)
            if let error {
                Text(error)
                    .font(.callout)
                    .foregroundStyle(.red)
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 20)
            }
            HStack {
                if busy { ProgressView().controlSize(.small) }
                Spacer()
                Button("Cancel", role: .cancel) { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button(action, action: submit)
                    .keyboardShortcut(.defaultAction)
                    .disabled(!canSubmit || busy)
            }
            .padding()
        }
        .frame(width: 480)
    }
}

private struct GenerateKeySheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var label = ""
    @State private var kind = KeyKind.ed25519
    @State private var passphrase = ""
    @State private var savePassphrase = true
    @State private var busy = false
    @State private var error: String?

    private var trimmedLabel: String { label.trimmingCharacters(in: .whitespaces) }

    var body: some View {
        KeySheetFrame(title: "Generate key", action: "Generate", canSubmit: !trimmedLabel.isEmpty, busy: busy, error: error, submit: submit) {
            TextField("Label", text: $label, prompt: Text("My laptop"))
            Picker("Type", selection: $kind) {
                ForEach(KeyKind.allCases) { Text($0.title).tag($0) }
            }
            Section {
                SecureField("Passphrase", text: $passphrase, prompt: Text("optional"))
                if !passphrase.isEmpty {
                    Toggle("Save passphrase in the vault", isOn: $savePassphrase)
                }
            } footer: {
                Text(passphrase.isEmpty
                     ? "Without a passphrase, Bowline protects the key with a random one kept in the vault."
                     : savePassphrase ? "Connections use the key without asking." : "You'll be asked for the passphrase once per app launch.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
    }

    private func submit() {
        busy = true
        error = nil
        Task {
            do {
                _ = try await model.generateKey(kind, label: trimmedLabel, passphrase: passphrase, savePassphrase: savePassphrase)
                dismiss()
            } catch {
                self.error = "\(error)"
            }
            busy = false
        }
    }
}

private struct ImportKeySheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var label = ""
    @State private var privateKey = ""
    @State private var passphrase = ""
    @State private var savePassphrase = true
    @State private var choosingFile = false
    @State private var busy = false
    @State private var error: String?

    private var trimmedLabel: String { label.trimmingCharacters(in: .whitespaces) }

    var body: some View {
        KeySheetFrame(title: "Import key", action: "Import",
                      canSubmit: !trimmedLabel.isEmpty && (privateKey.contains("PRIVATE KEY") || PPK.isPPK(privateKey)),
                      busy: busy, error: error, submit: submit) {
            TextField("Label", text: $label, prompt: Text("Work key"))
            Section {
                TextEditor(text: $privateKey)
                    .font(.system(.caption, design: .monospaced))
                    .frame(height: 140)
                    .overlay(alignment: .topLeading) {
                        if privateKey.isEmpty {
                            Text("Paste a private key, or drop a key file here (OpenSSH, PEM or PuTTY)")
                                .font(.callout)
                                .foregroundStyle(.tertiary)
                                .padding(6)
                                .allowsHitTesting(false)
                        }
                    }
                    .dropDestination(for: URL.self) { urls, _ in
                        guard let url = urls.first else { return false }
                        load(url)
                        return true
                    }
                Button("Choose File…") { choosingFile = true }
            } header: {
                Text("Private key")
            }
            Section {
                SecureField("Passphrase", text: $passphrase, prompt: Text("if the key has one"))
                if !passphrase.isEmpty {
                    Toggle("Save passphrase in the vault", isOn: $savePassphrase)
                }
            }
        }
        .fileImporter(isPresented: $choosingFile, allowedContentTypes: [.data, .text]) { result in
            if case let .success(url) = result { load(url) }
        }
    }

    private func load(_ url: URL) {
        guard let size = try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize, size <= 64 * 1024,
              let text = try? String(contentsOf: url, encoding: .utf8) else {
            error = "That file isn't a readable key."
            return
        }
        privateKey = text
        if trimmedLabel.isEmpty { label = url.deletingPathExtension().lastPathComponent }
    }

    private func submit() {
        busy = true
        error = nil
        Task {
            do {
                _ = try await model.importKey(label: trimmedLabel, privateKey: privateKey, passphrase: passphrase,
                                              savePassphrase: savePassphrase)
                dismiss()
            } catch {
                self.error = "\(error)"
            }
            busy = false
        }
    }
}

/// Label and certificate are editable. A saved passphrase can't be removed here: a generated key's is random,
/// and forgetting it would lock the key for good.
private struct KeyEditor: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var key: SSHKey
    @State private var certificate: String
    @State private var passphrase = ""

    init(key: SSHKey) {
        _key = State(initialValue: key)
        _certificate = State(initialValue: key.certificate ?? "")
    }

    private var certificateValid: Bool { certificate.isEmpty || KeyTool.isValidCertificate(certificate) }

    var body: some View {
        KeySheetFrame(title: "Edit key", action: "Save",
                      canSubmit: !key.label.trimmingCharacters(in: .whitespaces).isEmpty && certificateValid,
                      busy: false, error: nil, submit: save) {
            TextField("Label", text: $key.label)
            LabeledContent("Type", value: key.typeName)
            LabeledContent("Fingerprint") {
                Text(KeyTool.fingerprint(key.publicKey) ?? "").font(.callout.monospaced()).textSelection(.enabled)
            }
            if key.passphrase == nil {
                SecureField("Save passphrase", text: $passphrase, prompt: Text("asked when connecting"))
            } else {
                LabeledContent("Passphrase", value: "Saved in the vault")
            }
            Section {
                TextEditor(text: $certificate)
                    .font(.system(.caption, design: .monospaced))
                    .frame(height: 70)
                if !certificateValid {
                    Text("Paste the one-line contents of a …-cert.pub file").font(.caption).foregroundStyle(.red)
                }
            } header: {
                Text("OpenSSH certificate (optional)")
            }
        }
    }

    private func save() {
        key.label = key.label.trimmingCharacters(in: .whitespaces)
        let cert = certificate.trimmingCharacters(in: .whitespacesAndNewlines)
        key.certificate = cert.isEmpty ? nil : cert
        if !passphrase.isEmpty { key.passphrase = passphrase }
        model.upsert(key)
        dismiss()
    }
}

private struct ExportKeySheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    let key: SSHKey
    @State private var hostID: UUID?
    @State private var path = KeyExport.defaultPath
    @State private var attach = true
    @State private var busy = false
    @State private var error: String?

    private var hosts: [Host] {
        model.vault.hosts.sorted { $0.displayName.localizedStandardCompare($1.displayName) == .orderedAscending }
    }

    var body: some View {
        KeySheetFrame(title: "Export “\(key.label)”", action: "Export",
                      canSubmit: hostID != nil && !path.trimmingCharacters(in: .whitespaces).isEmpty,
                      busy: busy, error: error, submit: submit) {
            Picker("Host", selection: $hostID) {
                Text("Choose…").tag(UUID?.none)
                ForEach(hosts) { Text($0.displayName).tag(Optional($0.id)) }
            }
            TextField("File on the host", text: $path)
                .font(.body.monospaced())
            Toggle("Use this key for the host", isOn: $attach)
            Section {
            } footer: {
                Text("Bowline exports without asking for passwords. It reuses an open session to the host, or its saved password, and the host key must already be trusted.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
    }

    private func submit() {
        guard let hostID else { return }
        busy = true
        error = nil
        Task {
            do {
                try await model.exportKey(key.id, toHost: hostID, path: path.trimmingCharacters(in: .whitespaces), attach: attach)
                dismiss()
            } catch {
                self.error = "\(error)"
            }
            busy = false
        }
    }
}

// MARK: Identities

struct IdentitiesView: View {
    @Environment(AppModel.self) private var model
    @State private var selection: Set<UUID> = []
    @State private var editing: Identity?
    @State private var pendingDelete: Identity?

    private var identities: [Identity] {
        model.vault.identities.sorted { $0.label.localizedStandardCompare($1.label) == .orderedAscending }
    }

    var body: some View {
        VStack(spacing: 0) {
            ScreenHeader(title: "Identities", subtitle: identities.count == 1 ? "1 identity" : "\(identities.count) identities") {
                Button { editing = Identity(label: "") } label: { Label("New Identity", systemImage: "plus") }
                    .fixedSize()
            }
            Divider()
            List(selection: $selection) {
                ForEach(identities) { identity in
                    IdentityRow(identity: identity, keyLabel: model.vault.keys.first { $0.id == identity.keyID }?.label)
                        .tag(identity.id)
                }
            }
            .listStyle(.inset)
            .contextMenu(forSelectionType: UUID.self) { ids in
                if let identity = identities.first(where: { ids.contains($0.id) }), ids.count == 1 {
                    Button("Edit…") { editing = identity }
                    Divider()
                    Button("Delete…", role: .destructive) { pendingDelete = identity }
                }
            } primaryAction: { ids in
                editing = identities.first { ids.contains($0.id) }
            }
            .overlay {
                if identities.isEmpty {
                    ContentUnavailableView {
                        Label("No identities yet", systemImage: "person.crop.circle")
                    } description: {
                        Text("An identity is a username with a password or key. Pick it on hosts and groups instead of repeating credentials.")
                    } actions: {
                        Button("New Identity") { editing = Identity(label: "") }.controlSize(.large)
                    }
                }
            }
        }
        .sheet(item: $editing) { IdentityEditor(identity: $0, isNew: !model.vault.identities.contains($0)) }
        .confirmationDialog("Delete “\(pendingDelete?.label ?? "")”?",
                            isPresented: Binding(get: { pendingDelete != nil }, set: { if !$0 { pendingDelete = nil } })) {
            Button("Delete", role: .destructive) {
                if let identity = pendingDelete { model.deleteIdentity(identity.id) }
                pendingDelete = nil
            }
        } message: {
            Text("Hosts and groups using it keep their own settings.")
        }
    }
}

private struct IdentityRow: View {
    let identity: Identity
    let keyLabel: String?

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: "person.fill")
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(Color.accentColor)
                .frame(width: 32, height: 32)
                .background(Color.accentColor.opacity(0.14), in: RoundedRectangle(cornerRadius: 8))
            VStack(alignment: .leading, spacing: 2) {
                Text(identity.label).font(.body.weight(.medium)).lineLimit(1)
                Text(details).font(.callout).foregroundStyle(.secondary).lineLimit(1)
            }
            Spacer()
        }
        .padding(.vertical, 4)
    }

    private var details: String {
        var parts = [identity.username ?? "no username"]
        if identity.password != nil { parts.append("password") }
        if let keyLabel { parts.append("key “\(keyLabel)”") }
        return parts.joined(separator: " · ")
    }
}

private struct IdentityEditor: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var identity: Identity
    let isNew: Bool

    init(identity: Identity, isNew: Bool) {
        _identity = State(initialValue: identity)
        self.isNew = isNew
    }

    private var usernameValid: Bool { identity.username.map(SSHConfig.isValidUsername) ?? true }

    var body: some View {
        KeySheetFrame(title: isNew ? "New identity" : "Edit identity", action: isNew ? "Add Identity" : "Save",
                      canSubmit: !identity.label.trimmingCharacters(in: .whitespaces).isEmpty && usernameValid,
                      busy: false, error: nil, submit: save) {
            TextField("Label", text: $identity.label, prompt: Text("Deploy user"))
            TextField("Username", text: optional(\.username), prompt: Text("required by most servers"))
            if !usernameValid {
                Text("Usernames can't contain spaces, quotes, % or #").font(.caption).foregroundStyle(.red)
            }
            SecureField("Password", text: optional(\.password), prompt: Text("optional"))
            Picker("Key", selection: $identity.keyID) {
                Text("None").tag(UUID?.none)
                ForEach(model.vault.keys) { Text($0.label).tag(Optional($0.id)) }
            }
        }
    }

    private func optional(_ key: WritableKeyPath<Identity, String?>) -> Binding<String> {
        Binding(get: { identity[keyPath: key] ?? "" }, set: { identity[keyPath: key] = $0.isEmpty ? nil : $0 })
    }

    private func save() {
        identity.label = identity.label.trimmingCharacters(in: .whitespaces)
        model.upsert(identity)
        dismiss()
    }
}
