import BowlineCore
import Foundation
import SwiftTerm

/// Runs the agent's commands by typing them into a terminal session, then reads output and exit code back off its
/// screen between `CommandWrap`'s markers. Output is only ever taken from after the real start marker, which carries a
/// fresh nonce, so nothing that was in the pane before the command can reach the model.
@MainActor
final class TerminalExecutor: CommandExecutor {
    /// A typed command, until its end marker shows, its shell is replaced or the user releases the terminal.
    struct Run {
        let nonce: String
        /// What was typed, for the chat to show while it runs.
        let command: String
        /// The normal buffer's cursor row when it was typed: its output is read from here on.
        let row: Int
        /// The shell it was typed into: once another runs (exit, reconnect), it can't still be running.
        let pid: pid_t
        /// Ctrl-C was sent. bash still prints the end marker; zsh drops the rest of the line, so the end marker never
        /// shows and the user has to release the terminal once.
        var interrupted = false
    }

    private struct Ended: LocalizedError {
        var errorDescription: String? { "the terminal session has ended" }
    }

    private static let unread = "[output not captured: its start marker isn't in the terminal (output longer than the "
        + "scrollback, a cleared screen, or text left at the prompt). Rerun it piped into `tail -n 50` if you need it.]"

    private weak var session: TerminalSession?

    init(session: TerminalSession) {
        self.session = session
    }

    var isAlive: Bool { session?.state == .running }

    /// An AI command in this terminal may still be running, so nothing more is typed.
    var isBusy: Bool { session?.aiRun != nil }

    /// The user says the terminal is free again, e.g. after Ctrl-C on zsh, which never prints the end marker.
    func releaseTerminal() {
        session?.aiRun = nil
    }

    func run(_ command: String, timeout: Duration) async throws -> CommandOutcome {
        guard let session, isAlive else { throw Ended() }
        let view = session.view
        if let old = session.aiRun {
            guard Self.isOver(old, in: view) else {
                return Self.notTyped(old.interrupted
                    ? "A previous command was interrupted but hasn't finished in the terminal; nothing was typed."
                    : "A previous command is still running in the terminal; nothing was typed.")
            }
            session.aiRun = nil
        }
        guard let screen = view.terminalContentSnapshot(region: .history(maximumScrollbackRows: 0)) else { throw Ended() }
        // What's on the alt screen (less, vim, ssh into tmux) would take the line as keystrokes.
        guard !screen.inputState.isAlternateBuffer else {
            return Self.notTyped("The terminal is in a full-screen program; nothing was typed.")
        }
        try Task.checkCancellation()

        let run = Run(nonce: CommandWrap.nonce(), command: command, row: screen.cursorRow, pid: view.process.shellPid)
        session.aiRun = run
        // Left unfinished (timeout, Stop, exit): keep checking, so the terminal frees itself once it's over.
        defer { if session.aiRun?.nonce == run.nonce { Self.watch(run, on: session) } }
        view.send(txt: CommandWrap.wrapped(command, nonce: run.nonce) + "\r")  // as typed: no bracketed paste, so it runs

        let deadline = ContinuousClock.now + timeout
        while true {
            try await Task.sleep(for: .milliseconds(150))
            let (text, screen) = Self.read(run, in: view)
            if let done = CommandWrap.extract(from: text, nonce: run.nonce) {
                Self.clear(run, on: session)
                return CommandOutcome(output: done.output, exitCode: done.exitCode, truncated: done.truncated)
            }
            if let code = CommandWrap.exitCode(in: text, nonce: run.nonce) ?? CommandWrap.exitCode(in: screen, nonce: run.nonce) {
                Self.clear(run, on: session)
                return CommandOutcome(output: Self.unread, exitCode: code)
            }
            guard isAlive else { throw Ended() }
            if ContinuousClock.now >= deadline {
                // The output so far, after the real start marker only: what extract would return were the end marker
                // printed now. Empty if the start marker never printed (the line went to a busy program).
                let partial = CommandWrap.extract(from: text + "\n__BWL_E_\(run.nonce)_0__", nonce: run.nonce)
                return CommandOutcome(output: partial?.output ?? "", exitCode: nil,
                                      truncated: partial?.truncated ?? false, timedOut: true)
            }
        }
    }

    /// Ctrl-C, only while a command is in flight. The terminal stays busy until that command is known to be over.
    func interrupt() async {
        guard let session, session.aiRun != nil else { return }
        session.aiRun?.interrupted = true
        session.view.send(txt: "\u{03}")
    }

    private static func notTyped(_ reason: String) -> CommandOutcome {
        CommandOutcome(output: reason, exitCode: nil, timedOut: true)
    }

    private static func clear(_ run: Run, on session: TerminalSession) {
        if session.aiRun?.nonce == run.nonce { session.aiRun = nil }
    }

    private static func isOver(_ run: Run, in view: TermView) -> Bool {
        guard view.process.shellPid == run.pid else { return true }
        let (text, screen) = read(run, in: view)
        return (CommandWrap.exitCode(in: text, nonce: run.nonce) ?? CommandWrap.exitCode(in: screen, nonce: run.nonce)) != nil
    }

    /// Clears the session's busy state once `run` is over, checking every second while it's still the pending one.
    private static func watch(_ run: Run, on session: TerminalSession) {
        Task { [weak session] in
            while let s = session, s.aiRun?.nonce == run.nonce {
                if isOver(run, in: s.view) { return clear(run, on: s) }
                try? await Task.sleep(for: .seconds(1))
            }
        }
    }

    /// The normal buffer's rows from the run's start row on (its output is searched here), and the live screen's (its
    /// end marker is also looked for here, since `clear` renumbers rows from 0 and a screen cleared in place prints
    /// above the start row). The end marker only gives the exit code, so reading the screen for it returns nothing.
    private static func read(_ run: Run, in view: TermView) -> (run: String, screen: String) {
        guard var snap = view.terminalContentSnapshot(region: .history(maximumScrollbackRows: 0), buffer: .normal) else {
            return ("", "")
        }
        if snap.capturedRange.lowerBound > run.row {
            // ponytail: copies every row since the start on each poll; remember the start marker's row if huge
            // outputs make polling slow. A screen of slack covers output printed between the two copies.
            let depth = snap.liveTopRow - run.row + snap.inputState.dimensions.rows
            snap = view.terminalContentSnapshot(region: .history(maximumScrollbackRows: depth), buffer: .normal) ?? snap
        }
        return (join(snap.rows, from: run.row), join(snap.rows, from: snap.liveTopRow))
    }

    /// The rows from `row` on as text, soft-wrapped rows joined so a marker split at the right edge still matches.
    private static func join(_ rows: [TerminalContentRowSnapshot], from row: Int) -> String {
        var lines: [String] = []
        for r in rows where r.absoluteRow >= row {
            if r.isWrapped, !lines.isEmpty { lines[lines.count - 1] += r.text } else { lines.append(r.text) }
        }
        while lines.last?.isEmpty == true { lines.removeLast() }  // blank rows below the cursor
        return lines.joined(separator: "\n")
    }
}
