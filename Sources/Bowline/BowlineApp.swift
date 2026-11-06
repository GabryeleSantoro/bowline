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
        }
    }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        // Needed when run as a bare executable (`swift run`) rather than from the .app bundle.
        NSApp.setActivationPolicy(.regular)
        NSApp.activate()
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }

    /// Quitting kills every ssh child, so confirm while sessions are live (like Terminal.app).
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        let live = AppModel.shared.sessions.filter { $0.state == .running }.count
        guard live > 0 else { return .terminateNow }
        let alert = NSAlert()
        alert.messageText = "Quit Bowline?"
        alert.informativeText = live == 1 ? "1 session is still connected and will be closed."
                                          : "\(live) sessions are still connected and will be closed."
        alert.addButton(withTitle: "Quit")
        alert.addButton(withTitle: "Cancel")
        return alert.runModal() == .alertFirstButtonReturn ? .terminateNow : .terminateCancel
    }

    func applicationWillTerminate(_ notification: Notification) {
        AppModel.shared.shutdown()
    }
}

struct BowlineCommands: Commands {
    let model: AppModel

    var body: some Commands {
        CommandGroup(replacing: .newItem) {
            Button("New Host") { model.hostDraft = .init(host: Host(label: "", address: ""), isNew: true) }
                .keyboardShortcut("n")
            Button("New Group") { model.groupDraft = .init(group: HostGroup(label: ""), isNew: true) }
                .keyboardShortcut("n", modifiers: [.command, .shift])
            Divider()
            Button("New Tab") { model.showVault(focusSearch: true) }
                .keyboardShortcut("t")
            Button("Local Terminal") { model.openLocalTerminal() }
                .keyboardShortcut("l")
            Divider()
            Button("Close Tab") { model.closeCurrentTab() }
                .keyboardShortcut("w")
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
