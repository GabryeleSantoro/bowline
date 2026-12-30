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
                content(for: .sftp) { SFTPView() }
                ForEach(model.tabs) { tab in
                    content(for: .tab(tab.id)) {
                        PaneTree(layout: tab.zoomed ? .pane(tab.focus) : tab.layout, tab: tab, tabActive: model.selection == .tab(tab.id) && model.palette == nil)
                    }
                }
            }
            // zIndex: its suggestion popup draws over the terminal above it.
            if model.showCommandBar, case .tab = model.selection { CommandBar().zIndex(1) }
        }
        .ignoresSafeArea(edges: .top)
        .overlay { if let scope = model.palette { CommandPalette(scope: scope) } }
        .background(WindowChrome())
        .sheet(item: Binding(get: { model.prompts.first }, set: { _ in })) { PromptSheet(prompt: $0) }
        .sheet(item: $model.hostDraft) { HostEditor(draft: $0) }
        .sheet(item: $model.groupDraft) { GroupEditor(draft: $0) }
        .sheet(item: $model.snippetDraft) { SnippetEditor(draft: $0) }
        .sheet(item: $model.importDraft) { ImportSheet(draft: $0) }
        .inspector(isPresented: $model.showSnippets) { InspectorPanel() }
        .sheet(isPresented: $model.showSerial) { SerialSheet(last: model.lastSerial) }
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
            // Closing this window quits the app, so ask before it closes, not after: with the window already gone, the
            // cancelled "Quit Bowline?" alert would itself count as the last window closing, and be asked again forever.
            // ⌘W comes through here too (`performClose` clicks this button).
            let close = window.standardWindowButton(.closeButton)
            close?.target = NSApp
            close?.action = #selector(NSApplication.terminate(_:))
        }
    }

    func makeNSView(context: Context) -> ChromeView { ChromeView() }
    func updateNSView(_ view: ChromeView, context: Context) {}
}

/// Tabs drawn in the (hidden) title bar, Safari-style. Empty space drags the window.
struct TabStrip: View {
    @Environment(AppModel.self) private var model
    @State private var renaming: UUID?
    @State private var newName = ""

    var body: some View {
        HStack(spacing: 4) {
            TabItem(title: "Vault", icon: "server.rack", selected: model.selection == .vault) {
                model.selection = .vault
            }
            TabItem(title: "SFTP", icon: "folder", selected: model.selection == .sftp) {
                model.selection = .sftp
            }
            if !model.tabs.isEmpty {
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
        .alert("Rename Tab", isPresented: Binding(get: { renaming != nil }, set: { if !$0 { renaming = nil } })) {
            TextField("Name", text: $newName)
            Button("Rename") { if let renaming { model.renameTab(renaming, to: newName) } }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Leave empty to name the tab after its host.")
        }
    }

    private var sessionTabs: some View {
        HStack(spacing: 4) {
            ForEach(model.tabs) { tab in
                let panes = tab.layout.panes.compactMap(model.session)
                TabItem(title: model.title(of: tab) + (panes.count > 1 ? " +\(panes.count - 1)" : ""),
                        icon: tab.broadcast ? "dot.radiowaves.left.and.right"
                            : panes.count > 1 ? "rectangle.split.2x1" : panes.first?.hostID == nil ? "apple.terminal" : "terminal",
                        selected: model.selection == .tab(tab.id),
                        status: panes.contains { $0.state == .running } ? .green : .red,
                        badge: model.aiWaitingOffscreen(tab) ? "AI is waiting for approval"
                            : model.selection != .tab(tab.id) && panes.contains(where: \.hasActivity) ? "New output" : nil,
                        onClose: { model.closeTab(tab.id) }) {
                    model.selection = .tab(tab.id)
                }
                .simultaneousGesture(TapGesture(count: 2).onEnded { rename(tab) })
                .draggable(tab.id.uuidString)
                .dropDestination(for: String.self) { items, _ in
                    guard let id = items.first.flatMap(UUID.init(uuidString:)) else { return false }
                    model.moveTab(id, before: tab.id)
                    return true
                }
                .contextMenu {
                    Button("Rename…") { rename(tab) }
                    Button(tab.broadcast ? "Stop Broadcasting" : "Broadcast Input") {
                        model.selection = .tab(tab.id)
                        model.toggleBroadcast()
                    }
                    Divider()
                    Button("Close Tab") { model.closeTab(tab.id) }
                }
            }
            newTabMenu
        }
    }

    private func rename(_ tab: TerminalTab) {
        newName = tab.name ?? ""
        renaming = tab.id
    }

    private var newTabMenu: some View {
        Menu {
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
    /// An orange dot asking for attention, with this as its tooltip and accessibility label.
    var badge: String?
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
            if let badge {
                Circle().fill(.orange).frame(width: 6, height: 6)
                    .help(badge)
                    .accessibilityElement()
                    .accessibilityLabel(badge)
            }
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

/// A tab's split panes. HSplitView / VSplitView give native draggable dividers.
struct PaneTree: View {
    @Environment(AppModel.self) private var model
    let layout: PaneLayout
    let tab: TerminalTab
    let tabActive: Bool

    var body: some View {
        switch layout {
        case let .pane(id):
            if let session = model.session(id) {
                TerminalPane(session: session, isActive: tabActive && tab.focus == id,
                             dimmed: tab.layout.panes.count > 1 && tab.focus != id, broadcasting: tab.broadcast)
            }
        case let .split(.horizontal, children):
            HSplitView { panes(children) }
        case let .split(.vertical, children):
            VSplitView { panes(children) }
        }
    }

    private func panes(_ children: [PaneLayout]) -> some View {
        ForEach(children, id: \.panes.first) { PaneTree(layout: $0, tab: tab, tabActive: tabActive) }
    }
}

struct TerminalPane: View {
    @Environment(AppModel.self) private var model
    @Environment(\.colorScheme) private var colorScheme
    @AppStorage("darkTheme") private var darkTheme = TerminalTheme.defaultDark
    @AppStorage("lightTheme") private var lightTheme = TerminalTheme.defaultLight
    let session: TerminalSession
    let isActive: Bool
    var dimmed = false
    var broadcasting = false

    var body: some View {
        let theme = TerminalTheme.shown(host: session.themeName, app: colorScheme == .dark ? darkTheme : lightTheme)
        TerminalHost(view: session.view, isActive: isActive, theme: theme)
            .padding(.horizontal, 10)
            .padding(.vertical, 8)
            .background(Color(nsColor: NSColor(hex: theme.background)))
            .overlay(alignment: .topTrailing) {
                if session.hasActivity {
                    Circle().fill(.blue).frame(width: 8, height: 8).padding(6).allowsHitTesting(false)
                }
            }
            .overlay {
                if dimmed { Color.black.opacity(0.18).allowsHitTesting(false) }
            }
            .overlay {
                if broadcasting { Rectangle().strokeBorder(.orange.opacity(0.8), lineWidth: 2).allowsHitTesting(false) }
            }
            .overlay { if session.state == .running { AIChatCard(session: session) } }
            .frame(minWidth: 120, minHeight: 60)
            .overlay {
                if case let .exited(code) = session.state {
                    VStack(spacing: 12) {
                        Image(systemName: "cable.connector.slash")
                            .font(.system(size: 28, weight: .light))
                            .foregroundStyle(.secondary)
                        VStack(spacing: 3) {
                            Text("Disconnected").font(.headline)
                            if let at = session.reconnectAt {
                                Text("Reconnecting in \(Text(at, style: .timer))").foregroundStyle(.secondary).monospacedDigit()
                            } else {
                                Text(code.map { "Exit code \($0)" } ?? "The session ended").foregroundStyle(.secondary)
                            }
                        }
                        HStack {
                            Button("Close") { model.close(session.id) }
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

/// Hosts a session's terminal in a fresh container. When a split moves a pane, SwiftUI builds a new container and
/// the terminal moves into it; the old container is dropped empty, so tearing it down never touches the terminal.
private struct TerminalHost: NSViewRepresentable {
    @Environment(AppModel.self) private var model
    let view: TermView
    let isActive: Bool
    let theme: TerminalTheme
    @AppStorage("fontSize") private var fontSize = 13.0
    @AppStorage("fontFamily") private var fontFamily = ""
    @AppStorage("cursorStyle") private var cursorStyle = "block"
    @AppStorage("cursorBlink") private var cursorBlink = true
    @AppStorage("optionAsMeta") private var optionAsMeta = false

    final class Coordinator { var wasActive = false }
    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> NSView {
        let container = NSView()
        view.frame = container.bounds
        view.autoresizingMask = [.width, .height]
        container.addSubview(view)
        return container
    }

    func updateNSView(_ container: NSView, context: Context) {
        let font = terminalFont(family: fontFamily, size: fontSize)
        if view.font != font { view.font = font }
        if view.appliedTheme != theme {
            theme.apply(to: view)
            view.appliedTheme = theme
        }
        let cursor = "\(cursorStyle)-\(cursorBlink)"
        if view.appliedCursor != cursor {
            let style: CursorStyle = switch (cursorStyle, cursorBlink) {
            case ("bar", true): .blinkBar
            case ("bar", false): .steadyBar
            case ("underline", true): .blinkUnderline
            case ("underline", false): .steadyUnderline
            case (_, true): .blinkBlock
            case (_, false): .steadyBlock
            }
            view.setCursorStyle(style)
            view.appliedCursor = cursor
        }
        view.optionAsMetaKey = optionAsMeta
        // Only when the pane becomes active: an ordinary update (theme, font, title) must not take the keyboard from the
        // command bar or an AI command being edited.
        defer { context.coordinator.wasActive = isActive }
        if isActive, !context.coordinator.wasActive {
            DispatchQueue.main.async {
                // Whoever is writing to the AI goes on writing, now to this terminal's chat.
                guard !model.aiBarFocused else { return }
                // Leave focus alone when it's already inside this terminal (e.g. in its find bar).
                guard let window = view.window, !((window.firstResponder as? NSView)?.isDescendant(of: view) ?? false) else { return }
                window.makeFirstResponder(view)
            }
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
