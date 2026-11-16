import Foundation

/// Recognises a sudo password prompt on a terminal's cursor line. English only; anything else is simply not a match.
public enum SudoPrompt {
    /// The whole trimmed line must be the prompt, so a command or output that merely mentions one never matches.
    public static func isPrompt(_ cursorLine: String) -> Bool {
        let line = cursorLine.trimmingCharacters(in: .whitespaces)
        return line.wholeMatch(of: /\[sudo\] password for [^\s:]+:/) != nil || line == "Password:"
    }
}

/// When the sudo fill chip may show. Armed by a bar-sent sudo; disarms when no prompt appears within 8 s, when a prompt
/// that was showing goes away, when the pane changes, or after 60 s. Holds no secret.
public struct SudoArm: Sendable {
    private var pane: UUID?
    private var armedAt = Date.distantPast
    private var seen = false

    public init() {}

    public var isArmed: Bool { pane != nil }

    public mutating func arm(pane: UUID, at now: Date) { self.pane = pane; armedAt = now; seen = false }

    public mutating func disarm() { pane = nil }

    /// Whether the chip shows now. `promptVisible` is the focused pane's cursor line being a prompt with a password to fill.
    public mutating func observe(pane current: UUID?, promptVisible: Bool, at now: Date) -> Bool {
        guard pane != nil else { return false }
        let age = now.timeIntervalSince(armedAt)
        guard current == pane, (0..<60).contains(age), seen ? promptVisible : (0..<8).contains(age) else { disarm(); return false }
        if promptVisible { seen = true }
        return promptVisible
    }
}
