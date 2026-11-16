import Foundation

/// Recognises a sudo password prompt on a terminal's cursor line. English only; anything else is simply not a match.
public enum SudoPrompt {
    /// The whole trimmed line must be the prompt, so a command or output that merely mentions one never matches.
    public static func isPrompt(_ cursorLine: String) -> Bool {
        let line = cursorLine.trimmingCharacters(in: .whitespaces)
        return line.wholeMatch(of: /\[sudo\] password for [^\s:]+:/) != nil || line == "Password:"
    }
}
