import AppKit
import BowlineCore
import SwiftUI

struct BowlineApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate
    @State private var model = AppModel.shared

    var body: some Scene {
        Window("Bowline", id: "main") {
            RootView()
                .environment(model)
                .frame(minWidth: 860, minHeight: 520)
        }
        .windowStyle(.hiddenTitleBar) // the tab strip lives in the title bar
        .commands { BowlineCommands(model: model) }

        Settings {
            SettingsView()
                .environment(model)
        }
    }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    /// Before the first window shows, or it would flash in the other appearance.
    func applicationWillFinishLaunching(_ notification: Notification) { AppAppearance.applySaved() }

    func applicationDidFinishLaunching(_ notification: Notification) {
        // Needed when run as a bare executable (`swift run`) rather than from the .app bundle.
        NSApp.setActivationPolicy(.regular)
        NSApp.activate()    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }

    /// Quitting kills every ssh child, so confirm while sessions are live (like Terminal.app).
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        let live = AppModel.shared.sessions.filter { $0.state == .running }.count
        let moving = AppModel.shared.transfers.count(where: \.isActive)
        let tunnels = AppModel.shared.activeForwardCount
        guard live + moving + tunnels > 0 else { return .terminateNow }
        let alert = NSAlert()
        alert.messageText = "Quit Bowline?"
        alert.informativeText = [
            live == 0 ? nil : live == 1 ? "1 session is still connected and will be closed." : "\(live) sessions are still connected and will be closed.",
            moving == 0 ? nil : moving == 1 ? "1 file transfer will stop unfinished." : "\(moving) file transfers will stop unfinished.",
            tunnels == 0 ? nil : tunnels == 1 ? "1 port forward will stop." : "\(tunnels) port forwards will stop.",
        ].compactMap { $0 }.joined(separator: " ")
        alert.addButton(withTitle: "Quit")
        alert.addButton(withTitle: "Cancel")
        return alert.runModal() == .alertFirstButtonReturn ? .terminateNow : .terminateCancel
    }

    func applicationWillTerminate(_ notification: Notification) {
        AppModel.shared.shutdown()
    }
}

/// SwiftTerm's find bar reads the action from the sender's menu-item tag.
@MainActor private func findAction(_ action: NSTextFinder.Action) {
    let item = NSMenuItem()
    item.tag = action.rawValue
    NSApp.sendAction(#selector(NSResponder.performTextFinderAction(_:)), to: nil, from: item)
}

struct BowlineCommands: Commands {
    let model: AppModel
    @FocusedValue(\.filePane) var focusedPane

    var body: some Commands {
        CommandGroup(after: .toolbar) {
            // Hidden tabs only fade out, so a table there can keep focus: the SFTP tab must be showing too.
            let pane = model.selection == .sftp ? focusedPane : nil
            Button("Refresh") { if let pane { model.refresh(pane) } }
                .keyboardShortcut("r").disabled(pane == nil)
            Toggle("Show Hidden Files", isOn: Binding(get: { pane?.showHidden ?? false }, set: { pane?.showHidden = $0 }))
                .keyboardShortcut(".", modifiers: [.command, .shift]).disabled(pane == nil)
            Divider()
            Button("AI") { model.aiOpen() }
                .keyboardShortcut("i", modifiers: [.command, .shift]).disabled(model.currentTabIndex == nil)
            Button("Session Logs") { model.showLogs() }
                .keyboardShortcut("l", modifiers: [.command, .shift])
            Button("Snippets") { model.showSnippets.toggle() }
                .keyboardShortcut(".")
            Divider()
        }
        CommandGroup(replacing: .newItem) {
            Button("New Host") { model.hostDraft = .init(host: Host(label: "", address: ""), isNew: true) }
                .keyboardShortcut("n")
            Button("New Group") { model.groupDraft = .init(group: HostGroup(label: ""), isNew: true) }
                .keyboardShortcut("n", modifiers: [.command, .shift])
            Menu("Import Hosts") { ImportMenuItems(model: model) }.disabled(model.loadError != nil)
            Menu("Export Hosts") {
                Button("As SSH Config…") { model.exportHosts(.sshConfig) }.disabled(model.vault.hosts.isEmpty)
                Button("As CSV…") { model.exportHosts(.csv) }.disabled(model.vault.hosts.isEmpty)
                Divider()
                Button("Blank CSV Template…") { model.exportHosts(.csvTemplate) }
            }
            Divider()
            Button("New Tab") { model.showVault(focusSearch: true) }
                .keyboardShortcut("t")
            Button("Local Terminal") { model.openLocalTerminal() }
                .keyboardShortcut("l")
            Button("Serial Connection…") { model.showSerial = true }
                .keyboardShortcut("s", modifiers: [.command, .option])
            Divider()
            Button((model.currentTabIndex.map { model.tabs[$0].layout.panes.count } ?? 0) > 1 ? "Close Pane" : "Close Tab") {
                model.closeCurrentTab()
            }
            .keyboardShortcut("w")
        }
        // Rebinding: System Settings → Keyboard → Keyboard Shortcuts → App Shortcuts matches these titles.
        CommandGroup(replacing: .textEditing) {
            Button("Find…") { findAction(.showFindInterface) }.keyboardShortcut("f")
            Button("Find Next") { findAction(.nextMatch) }.keyboardShortcut("g")
            Button("Find Previous") { findAction(.previousMatch) }.keyboardShortcut("g", modifiers: [.command, .shift])
        }
        CommandMenu("Terminal") {
            let inTab = model.currentTabIndex != nil
            Button("Command Palette…") { model.palette = .all }.keyboardShortcut("k")
            Button("Go to Tab…") { model.palette = .tabs }.keyboardShortcut("j")
            Divider()
            Button("Split Right") { model.splitCurrent(.horizontal) }.keyboardShortcut("d").disabled(!inTab)
            Button("Split Down") { model.splitCurrent(.vertical) }.keyboardShortcut("d", modifiers: [.command, .shift]).disabled(!inTab)
            Button("Select Next Pane") { model.focusAdjacentPane(1) }.keyboardShortcut("]").disabled(!inTab)
            Button("Select Previous Pane") { model.focusAdjacentPane(-1) }.keyboardShortcut("[").disabled(!inTab)
            Button("Zoom Pane") { model.toggleZoom() }.keyboardShortcut(.return, modifiers: [.command, .shift]).disabled(!inTab)
            Toggle("Broadcast Input", isOn: Binding(get: { model.currentTabIndex.map { model.tabs[$0].broadcast } ?? false },
                                                    set: { _ in model.toggleBroadcast() }))
                .keyboardShortcut("b").disabled(!inTab)
            Toggle("Command Bar", isOn: Bindable(model).showCommandBar).keyboardShortcut(";").disabled(!inTab)
            Button("Save Workspace…") { model.saveCurrentWorkspace() }.keyboardShortcut("s").disabled(!inTab)
            Divider()
            Button("Bigger") { model.zoom(1) }.keyboardShortcut("+")
            Button("Smaller") { model.zoom(-1) }.keyboardShortcut("-")
            Button("Actual Size") { model.zoom(nil) }.keyboardShortcut("0")
        }
        CommandGroup(before: .windowArrangement) {
            Button("Show Previous Tab") { model.selectAdjacentTab(-1) }
                .keyboardShortcut("[", modifiers: [.command, .shift])
            Button("Show Next Tab") { model.selectAdjacentTab(1) }
                .keyboardShortcut("]", modifiers: [.command, .shift])
            ForEach(1..<10) { i in
                Button("Select Tab \(i)") { model.selectTab(at: i - 1) }
                    .keyboardShortcut(KeyEquivalent(Character("\(i)")))
            }
            Divider()
        }
    }
}
