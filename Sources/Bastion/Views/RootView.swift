import BastionCore
import SwiftTerm
import SwiftUI

struct RootView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        @Bindable var model = model
        if let error = model.loadError {
            ContentUnavailableView {
                Label("Vault Unavailable", systemImage: "lock.trianglebadge.exclamationmark")
            } description: {
                Text(error)
            }
        } else {
            VStack(spacing: 0) {
                TabBar()
                Divider()
                ZStack {
                    content(for: .vault) { HostsView() }
                    ForEach(model.sessions) { session in
                        content(for: .session(session.id)) {
                            TerminalPane(session: session, isActive: model.selection == .session(session.id))
                        }
                    }
                }
            }
            .sheet(item: Binding(get: { model.prompts.first }, set: { _ in })) { PromptSheet(prompt: $0) }
            .sheet(item: $model.hostDraft) { HostEditor(draft: $0) }
            .sheet(item: $model.groupDraft) { GroupEditor(draft: $0) }
            .alert("Error", isPresented: Binding(get: { model.saveError != nil }, set: { if !$0 { model.saveError = nil } })) {
                Button("OK") {}
            } message: {
                Text(model.saveError ?? "")
            }
        }
    }

    /// Keeps every tab alive (terminals must not be torn down) and shows only the selected one.
    private func content(for tab: TabSelection, @ViewBuilder _ view: () -> some View) -> some View {
        let active = model.selection == tab
        return view().opacity(active ? 1 : 0).allowsHitTesting(active).accessibilityHidden(!active)
    }
}

struct TabBar: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        HStack(spacing: 4) {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 4) {
                    tab(.vault, title: "Vault", icon: "server.rack", status: nil, closable: false)
                    ForEach(model.sessions) { s in
                        tab(.session(s.id), title: s.title, icon: s.hostID == nil ? "apple.terminal" : "terminal",
                            status: s.state == .running ? .green : .red, closable: true)
                    }
                }
            }
            Menu {
                Button("Local Terminal") { model.openLocalTerminal() }
                if !model.vault.hosts.isEmpty {
                    Divider()
                    ForEach(model.vault.hosts.sorted { $0.label < $1.label }) { host in
                        Button(host.label.isEmpty ? host.address : host.label) { model.connect(host) }
                    }
                }
            } label: {
                Image(systemName: "plus")
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .fixedSize()
            .help("New tab")
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 5)
        .background(.bar)
    }

    private func tab(_ selection: TabSelection, title: String, icon: String, status: SwiftUI.Color?, closable: Bool) -> some View {
        let selected = model.selection == selection
        return HStack(spacing: 6) {
            Image(systemName: icon).imageScale(.small)
            Text(title).lineLimit(1)
            if let status { Circle().fill(status).frame(width: 6, height: 6) }
            if closable, case let .session(id) = selection {
                Button { model.close(id) } label: { Image(systemName: "xmark").imageScale(.small) }
                    .buttonStyle(.borderless)
                    .help("Close tab")
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 4)
        .frame(maxWidth: 200)
        .background(selected ? SwiftUI.Color.accentColor.opacity(0.18) : .clear, in: RoundedRectangle(cornerRadius: 6))
        .contentShape(Rectangle())
        .onTapGesture { model.selection = selection }
        .onMiddleClick { if closable, case let .session(id) = selection { model.close(id) } }
    }
}

private extension View {
    func onMiddleClick(_ action: @escaping () -> Void) -> some View {
        overlay(MiddleClickCatcher(action: action))
    }
}

/// SwiftUI has no middle-click gesture; this transparent view catches `otherMouseUp` and passes other clicks through.
private struct MiddleClickCatcher: NSViewRepresentable {
    let action: () -> Void

    final class CatcherView: NSView {
        var action: () -> Void = {}
        override func otherMouseUp(with event: NSEvent) { if event.buttonNumber == 2 { action() } }
        override func hitTest(_ point: NSPoint) -> NSView? {
            NSApp.currentEvent?.type == .otherMouseUp || NSApp.currentEvent?.type == .otherMouseDown ? self : nil
        }
    }

    func makeNSView(context: Context) -> CatcherView { CatcherView() }
    func updateNSView(_ view: CatcherView, context: Context) { view.action = action }
}

struct TerminalPane: View {
    @Environment(AppModel.self) private var model
    let session: TerminalSession
    let isActive: Bool

    var body: some View {
        TerminalHost(view: session.view, isActive: isActive)
            .overlay {
                if case let .exited(code) = session.state {
                    VStack(spacing: 10) {
                        Text("Disconnected").font(.headline)
                        Text(code.map { "Exit code \($0)" } ?? "The session ended").foregroundStyle(.secondary)
                        HStack {
                            Button("Close") { model.close(session.id) }
                            Button("Reconnect") { session.start() }
                                .keyboardShortcut(.defaultAction)
                        }
                    }
                    .padding(20)
                    .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12))
                }
            }
    }
}

private struct TerminalHost: NSViewRepresentable {
    let view: LocalProcessTerminalView
    let isActive: Bool
    @AppStorage("fontSize") private var fontSize = 13.0

    func makeNSView(context: Context) -> LocalProcessTerminalView { view }

    func updateNSView(_ view: LocalProcessTerminalView, context: Context) {
        if view.font.pointSize != fontSize {
            view.font = NSFont.monospacedSystemFont(ofSize: fontSize, weight: .regular)
        }
        if isActive {
            DispatchQueue.main.async { view.window?.makeFirstResponder(view) }
        }
    }
}

struct PromptSheet: View {
    @Environment(AppModel.self) private var model
    let prompt: PendingPrompt
    @State private var text = ""
    @State private var savePassword = false

    private var isHostKey: Bool { prompt.kind == .hostKeyConfirm }
    private var isPassword: Bool { if case .password = prompt.kind { true } else { false } }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Label(isHostKey ? "Verify Host Key" : "Authentication Required",
                  systemImage: isHostKey ? "checkmark.shield" : "key.fill")
                .font(.headline)
            Text(prompt.sessionTitle).foregroundStyle(.secondary)
            ScrollView {
                Text(prompt.message.trimmingCharacters(in: .whitespacesAndNewlines))
                    .font(.system(.callout, design: .monospaced))
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .frame(maxHeight: 160)
            if !isHostKey {
                SecureField("Response", text: $text)
                    .onSubmit(submit)
                if isPassword, prompt.hostID != nil {
                    Toggle("Save password to host", isOn: $savePassword)
                }
            }
            HStack {
                Spacer()
                Button("Cancel", role: .cancel) { model.answer(prompt, with: isHostKey ? "no" : nil) }
                    .keyboardShortcut(.cancelAction)
                Button(isHostKey ? "Accept & Save" : "Continue", action: submit)
                    .keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
        .frame(width: 480)
    }

    private func submit() {
        if isHostKey {
            model.answer(prompt, with: "yes")
            return
        }
        if savePassword, isPassword, let hostID = prompt.hostID {
            model.savePassword(text, forHost: hostID)
        }
        model.answer(prompt, with: text)
    }
}
