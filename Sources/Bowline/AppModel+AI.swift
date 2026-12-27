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
