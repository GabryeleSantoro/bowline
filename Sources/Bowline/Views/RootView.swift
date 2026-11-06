import BowlineCore
import SwiftTerm
import SwiftUI

struct RootView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        @Bindable var model = model
        VStack(spacing: 0) {
            TabStrip()
            Divider()
            ZStack {
                content(for: .vault) {
                    if let error = model.loadError {
                        ContentUnavailableView {
                            Label("Vault Unavailable", systemImage: "lock.trianglebadge.exclamationmark")
                        } description: {
                            Text(error)
                        } actions: {
                            Button("Open Local Terminal") { model.openLocalTerminal() }
                        }
                    } else {
                        HostsView()
                    }
                }
                ForEach(model.sessions) { session in
                    content(for: .session(session.id)) {
                        TerminalPane(session: session, isActive: model.selection == .session(session.id))
                    }
                }
            }
        }
        .ignoresSafeArea(edges: .top)
        .background(WindowChrome())
        .sheet(item: Binding(get: { model.prompts.first }, set: { _ in })) { PromptSheet(prompt: $0) }
        .sheet(item: $model.hostDraft) { HostEditor(draft: $0) }
        .sheet(item: $model.groupDraft) { GroupEditor(draft: $0) }
        .alert("Error", isPresented: Binding(get: { model.saveError != nil }, set: { if !$0 { model.saveError = nil } })) {
            Button("OK") {}
        } message: {
            Text(model.saveError ?? "")
        }
    }

    /// Keeps every tab alive (terminals must not be torn down) and shows only the selected one.
    private func content(for tab: TabSelection, @ViewBuilder _ view: () -> some View) -> some View {
        let active = model.selection == tab
        return view().opacity(active ? 1 : 0).allowsHitTesting(active).accessibilityHidden(!active)
    }
}

/// An empty compact toolbar makes AppKit give the hidden title bar 38pt and centre the traffic lights in it,
/// so they line up with the tab strip.
private struct WindowChrome: NSViewRepresentable {
    final class ChromeView: NSView {
        override func viewDidMoveToWindow() {
            guard let window, window.toolbar == nil else { return }
            window.toolbar = NSToolbar()
            window.toolbarStyle = .unifiedCompact
            window.titleVisibility = .hidden
        }
    }

    func makeNSView(context: Context) -> ChromeView { ChromeView() }
    func updateNSView(_ view: ChromeView, context: Context) {}
}

/// Tabs drawn in the (hidden) title bar, Safari-style. Empty space drags the window.
struct TabStrip: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        HStack(spacing: 4) {
            TabItem(title: "Vault", icon: "server.rack", selected: model.selection == .vault) {
                model.selection = .vault
            }
            if !model.sessions.isEmpty {
                Divider().frame(height: 16).padding(.horizontal, 2)
            }
            // Hug the tabs while they fit (so the rest of the strip stays draggable), scroll once they don't.
            ViewThatFits(in: .horizontal) {
                sessionTabs
                ScrollView(.horizontal, showsIndicators: false) { sessionTabs }
            }
            Spacer(minLength: 40)
        }
        .padding(.leading, 80) // traffic lights
        .padding(.trailing, 10)
        .frame(height: 38)
        .background {
            Color.clear
                .contentShape(Rectangle())
                .gesture(WindowDragGesture())
                .onTapGesture(count: 2) {
                    let window = NSApp.keyWindow
                    UserDefaults.standard.string(forKey: "AppleActionOnDoubleClick") == "Minimize"
                        ? window?.miniaturize(nil) : window?.zoom(nil)
                }
        }
        .allowsWindowActivationEvents(true)
    }

    private var sessionTabs: some View {
        HStack(spacing: 4) {
            ForEach(model.sessions) { s in
                TabItem(title: s.title, icon: s.hostID == nil ? "apple.terminal" : "terminal",
                        selected: model.selection == .session(s.id),
                        status: s.state == .running ? .green : .red,
                        onClose: { model.close(s.id) }) {
                    model.selection = .session(s.id)
                }
            }
            newTabMenu
        }
    }

    private var newTabMenu: some View {
        Menu {
            Button("Quick Connect…") { model.showVault(focusSearch: true) }
            Button("Local Terminal") { model.openLocalTerminal() }
            if !model.vault.hosts.isEmpty {
                Section("Hosts") {
                    ForEach(model.vault.hosts.sorted { $0.displayName.localizedStandardCompare($1.displayName) == .orderedAscending }) { host in
                        Button(host.displayName) { model.connect(host) }
                    }
                }
            }
        } label: {
            Image(systemName: "plus")
                .font(.system(size: 12, weight: .medium))
                .frame(width: 26, height: 26)
                .contentShape(Rectangle())
        }
        .menuStyle(.button)
        .buttonStyle(.borderless)
        .menuIndicator(.hidden)
        .fixedSize()
        .help("New tab")
    }
}

private struct TabItem: View {
    let title: String
    let icon: String
    let selected: Bool
    var status: SwiftUI.Color?
    var onClose: (() -> Void)?
    let onSelect: () -> Void
    @State private var hovering = false

    var body: some View {
        HStack(spacing: 7) {
            Image(systemName: icon)
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(selected ? .primary : .secondary)
            Text(title)
                .lineLimit(1)
                .truncationMode(.middle)
            if let onClose {
                Spacer(minLength: 0)
                // The status dot turns into a close button on hover (keeps the tab width stable).
                ZStack {
                    if hovering {
                        Button(action: onClose) {
                            Image(systemName: "xmark").font(.system(size: 9, weight: .bold))
                                .frame(width: 16, height: 16)
                                .background(Color.primary.opacity(0.08), in: RoundedRectangle(cornerRadius: 4))
                        }
                        .buttonStyle(.plain)
                        .help("Close tab (⌘W)")
                    } else if let status {
                        Circle().fill(status).frame(width: 6, height: 6)
                    }
                }
                .frame(width: 16, height: 16)
            }
        }
        .font(.system(size: 12, weight: selected ? .semibold : .regular))
        .foregroundStyle(selected ? .primary : .secondary)
        .padding(.leading, 10)
        .padding(.trailing, onClose == nil ? 10 : 6)
        .frame(width: onClose == nil ? nil : 168, height: 28)
        .background(RoundedRectangle(cornerRadius: 7)
            .fill(Color.primary.opacity(selected ? 0.11 : hovering ? 0.05 : 0)))
        .contentShape(RoundedRectangle(cornerRadius: 7))
        .onHover { hovering = $0 }
        .onTapGesture(perform: onSelect)
        .onMiddleClick { onClose?() }
        .animation(.easeOut(duration: 0.12), value: hovering)
        .help(title)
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
            .padding(.horizontal, 10)
            .padding(.vertical, 8)
            .background(Color(nsColor: TerminalTheme.background))
            .overlay {
                if case let .exited(code) = session.state {
                    VStack(spacing: 12) {
                        Image(systemName: "cable.connector.slash")
                            .font(.system(size: 28, weight: .light))
                            .foregroundStyle(.secondary)
                        VStack(spacing: 3) {
                            Text("Disconnected").font(.headline)
                            Text(code.map { "Exit code \($0)" } ?? "The session ended").foregroundStyle(.secondary)
                        }
                        HStack {
                            Button("Close Tab") { model.close(session.id) }
                            Button("Reconnect") { session.start() }
                                .keyboardShortcut(.defaultAction)
                        }
                        .controlSize(.large)
                    }
                    .padding(.horizontal, 28)
                    .padding(.vertical, 22)
                    .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 14))
                    .shadow(color: .black.opacity(0.35), radius: 24, y: 8)
                    .environment(\.colorScheme, .dark)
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
            HStack(spacing: 12) {
                Image(systemName: isHostKey ? "checkmark.shield" : "key.fill")
                    .font(.system(size: 18, weight: .medium))
                    .foregroundStyle(isHostKey ? .orange : Color.accentColor)
                    .frame(width: 36, height: 36)
                    .background((isHostKey ? SwiftUI.Color.orange : .accentColor).opacity(0.14), in: RoundedRectangle(cornerRadius: 9))
                VStack(alignment: .leading, spacing: 2) {
                    Text(isHostKey ? "Verify host key" : "Authentication required").font(.headline)
                    Text(prompt.sessionTitle).font(.callout).foregroundStyle(.secondary)
                }
            }
            ScrollView {
                Text(prompt.message.trimmingCharacters(in: .whitespacesAndNewlines))
                    .font(.system(.callout, design: .monospaced))
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(10)
            }
            .frame(maxHeight: 160)
            .fixedSize(horizontal: false, vertical: true)
            .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 8))
            if !isHostKey {
                SecureField("Response", text: $text)
                    .textFieldStyle(.roundedBorder)
                    .onSubmit(submit)
                if isPassword, prompt.hostID != nil {
                    Toggle("Save password to host", isOn: $savePassword)
                }
            }
            HStack {
                Spacer()
                Button("Cancel", role: .cancel) { model.answer(prompt, with: isHostKey ? "no" : nil) }
                    .keyboardShortcut(.cancelAction)
                Button(isHostKey ? "Trust & Connect" : "Continue", action: submit)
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
