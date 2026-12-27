import AppKit
import BowlineCore

/// What the command bar's field writes to: the terminal, or the focused terminal's AI chat.
enum BarMode { case command, ai }

/// The app's side of the AI chats, one per terminal (`TerminalSession.chat`).
extension AppModel {
    var aiConfigured: Bool { !(vault.ai?.model.trimmingCharacters(in: .whitespaces).isEmpty ?? true) }

    /// ⇧⌘I: the command bar in AI mode for the focused terminal, with its chat showing.
    func aiOpen() {
        guard let pane = focusedPane else { return NSSound.beep() }
        pane.chat.hidden = false
        barMode = .ai
        showCommandBar = true
        barFocusRequest += 1
        // Claimed now, not once the field has it: a closing palette makes the pane active in between, and what the user
        // types next would go to the shell. Only when there will be a field.
        if aiConfigured, loadError == nil { aiBarFocused = true }
    }

    func aiSend(_ text: String, in session: TerminalSession) {
        guard session.state == .running else { return }
        session.chat.send(text, settings: vault.ai, client: { URLSessionChatClient(settings: $0) },
                          executor: TerminalExecutor(session: session))
    }

    /// Ends the running send. When idle after a timeout pause, sends Ctrl-C to the command still running instead, once:
    /// a second one would hit whatever the user runs there by then.
    func aiStop(_ session: TerminalSession) {
        if session.chat.busy { return session.chat.stop() }
        guard let run = session.aiRun, !run.interrupted else { return }
        let executor = TerminalExecutor(session: session)
        Task { await executor.interrupt() }
    }

    /// The user says the terminal is free again (zsh never prints the end marker after Ctrl-C). Not while a send runs:
    /// the command may be in flight.
    func aiReleaseTerminal(_ session: TerminalSession) {
        guard !session.chat.busy else { return }
        session.aiRun = nil
    }

    /// "Local", or "Local (tab 4, pane 2)" when another terminal has the same title: which one gets Full access must be
    /// clear. Numbered like ⌘4.
    func aiLabel(_ session: TerminalSession) -> String {
        guard sessions.count(where: { $0.title == session.title }) > 1,
              let tab = tabs.first(where: { $0.layout.panes.contains(session.id) }),
              let n = tabOrder.firstIndex(of: .tab(tab.id)) else { return session.title }
        let panes = tab.layout.panes
        let pane = panes.count > 1 ? panes.firstIndex(of: session.id).map { ", pane \($0 + 1)" } ?? "" : ""
        return "\(session.title) (tab \(n + 1)\(pane))"
    }

    /// An approval is on screen, in any pane of the showing tab.
    var aiApprovalShowing: Bool {
        guard let t = currentTabIndex else { return false }
        return tabs[t].layout.panes.contains { id in
            session(id)?.chat.pendingApproval != nil && (!tabs[t].zoomed || tabs[t].focus == id)
        }
    }

    /// An approval waits in `tab` where the user can't see it: another tab is showing, or another pane is zoomed.
    func aiWaitingOffscreen(_ tab: TerminalTab) -> Bool {
        tab.layout.panes.contains { id in
            session(id)?.chat.pendingApproval != nil && (selection != .tab(tab.id) || (tab.zoomed && tab.focus != id))
        }
    }

    /// Runs on every keystroke in Settings.
    func aiSaveSettings(_ s: AISettings) {
        vault.ai = vault.ai.map { s.droppingKey(movedFrom: $0) } ?? s
        sessions.forEach { $0.chat.providerChanged(to: vault.ai) }
    }
}
