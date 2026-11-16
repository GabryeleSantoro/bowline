import Foundation

/// Plain-chat text-to-command: one request in, one command line out. Sends no tools, terminal text or history.
public enum CommandPrompt {
    public static func messages(request: String, os: String?, shell: String?) -> [ChatMessage] {
        var env = ""
        if let os, !os.isEmpty { env += " The target system is \(os)." }
        if let shell, !shell.isEmpty { env += " The shell is \(shell)." }
        let system = "You turn the user's request into a shell command.\(env) Output only one command, no explanation, no markdown, no code fences. The command is shown to the user for review and is not run automatically."
        return [ChatMessage(role: .system, content: system), ChatMessage(role: .user, content: request)]
    }

    /// First non-empty command line, without code fences or a leading `$ `. nil when nothing is left.
    public static func clean(_ reply: String) -> String? {
        for raw in reply.split(whereSeparator: \.isNewline) {
            var line = raw.trimmingCharacters(in: .whitespaces)
            if line.hasPrefix("```") { continue }
            if line.hasPrefix("$ ") { line = String(line.dropFirst(2)).trimmingCharacters(in: .whitespaces) }
            if !line.isEmpty { return line }
        }
        return nil
    }

    /// Throws `ChatError.api` when the model returns no command.
    public static func generate(request: String, os: String?, shell: String?, client: ChatClient) async throws -> String {
        var reply = ""
        for try await event in client.stream(messages: messages(request: request, os: os, shell: shell)) {
            if case .text(let t) = event { reply += t }
        }
        guard let line = clean(reply) else { throw ChatError.api("The model returned no command") }
        return line
    }
}
