import BowlineCore
import Foundation
import SwiftTerm

/// Runs the agent's commands by typing them into a terminal session, then reads output and exit code back off its
/// screen between `CommandWrap`'s markers.
@MainActor
final class TerminalExecutor: CommandExecutor {
    /// A typed command, until its end marker shows.
    private struct Run {
        let nonce: String
        /// The normal buffer's cursor row and first screen row when it was typed; nil when the alt screen was up (tmux,
        /// screen), whose rows renumber as it scrolls.
        let start: (row: Int, top: Int)?
        /// The shell it was typed into: once another runs (exit, reconnect), it can't still be running.
        let pid: pid_t
    }

    private struct Ended: LocalizedError {
        var errorDescription: String? { "the terminal session has ended" }
    }

    private weak var session: TerminalSession?
    /// Stays set after a timeout, so nothing more is typed into what may be a program waiting for input.
    private var inFlight: Run?

    init(session: TerminalSession) {
        self.session = session
    }

    var isAlive: Bool { session?.state == .running }

    func run(_ command: String, timeout: Duration) async throws -> CommandOutcome {
        guard let view = session?.view, isAlive else { throw Ended() }
        if let old = inFlight, old.pid == view.process.shellPid,
           CommandWrap.extract(from: Self.text(of: old, in: view), nonce: old.nonce) == nil {
            return CommandOutcome(output: "A previous command is still running in the terminal; nothing was typed.",
                                  exitCode: nil, timedOut: true)
        }
        inFlight = nil
        try Task.checkCancellation()

        let screen = view.terminalContentSnapshot(region: .history(maximumScrollbackRows: 0))
        let run = Run(nonce: CommandWrap.nonce(),
                      start: screen.flatMap { $0.inputState.isAlternateBuffer ? nil : ($0.cursorRow, $0.liveTopRow) },
                      pid: view.process.shellPid)
        inFlight = run
        view.send(txt: CommandWrap.wrapped(command, nonce: run.nonce) + "\r")  // as typed: no bracketed paste, so it runs

        let deadline = ContinuousClock.now + timeout
        while true {
            try await Task.sleep(for: .milliseconds(150))
            let text = Self.text(of: run, in: view)
            if let done = CommandWrap.extract(from: text, nonce: run.nonce) {
                inFlight = nil
                return CommandOutcome(output: done.output, exitCode: done.exitCode, truncated: done.truncated)
            }
            guard isAlive else { throw Ended() }
            if ContinuousClock.now >= deadline {
                // The output so far: what extract would return were the end marker printed now.
                let partial = CommandWrap.extract(from: text + "\n__BWL_E_\(run.nonce)_0__", nonce: run.nonce)
                return CommandOutcome(output: partial?.output ?? "", exitCode: nil,
                                      truncated: partial?.truncated ?? false, timedOut: true)
            }
        }
    }

    /// Ctrl-C, only while a command is in flight.
    func interrupt() async {
        guard inFlight != nil else { return }
        // bash and zsh drop the rest of the line on Ctrl-C, so its end marker never prints: waiting for it would
        // refuse every later command.
        inFlight = nil
        session?.view.send(txt: "\u{03}")
    }

    /// The text to find the run's markers in: its rows from its start row on, soft-wrapped rows joined so a marker
    /// split at the right edge still matches.
    private static func text(of run: Run, in view: TermView) -> String {
        let kind: Terminal.BufferKind = run.start == nil ? .alt : .normal
        guard var snap = view.terminalContentSnapshot(region: .history(maximumScrollbackRows: 0), buffer: kind) else { return "" }
        // Rows above the start row predate this command, so they're skipped even when a screen cleared in place puts the
        // end up there (that times out instead). Row 0 is read only with no scrollback yet (`clear` then erases the
        // whole buffer) or after the scrollback was cleared (`clear` again), which renumbers rows from 0.
        var start = 0
        if let s = run.start, snap.liveTopRow != 0, snap.liveTopRow >= s.top || snap.cursorRow >= s.row { start = s.row }
        if snap.capturedRange.lowerBound > start {
            // ponytail: copies every row since the start on each poll; remember the start marker's row if huge
            // outputs make polling slow. A screen of slack covers output printed between the two copies.
            let depth = snap.liveTopRow - start + snap.inputState.dimensions.rows
            snap = view.terminalContentSnapshot(region: .history(maximumScrollbackRows: depth), buffer: kind) ?? snap
        }
        var lines: [String] = []
        for row in snap.rows where row.absoluteRow >= start {
            if row.isWrapped, !lines.isEmpty { lines[lines.count - 1] += row.text } else { lines.append(row.text) }
        }
        while lines.last?.isEmpty == true { lines.removeLast() }  // blank rows below the cursor
        // A stand-in for when the start marker is gone (output longer than the scrollback, `clear`): only rows from the
        // run's start are read, so what follows is still its output, and the real marker, when there, comes later and
        // wins. Not on the alt screen, which is read whole and may show other tmux panes.
        if run.start != nil { lines.insert("__BWL_S_\(run.nonce)__", at: 0) }
        return lines.joined(separator: "\n")
    }
}
