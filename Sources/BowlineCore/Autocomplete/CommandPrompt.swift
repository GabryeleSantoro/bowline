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

    static let snippetSystem = "You write a reusable terminal snippet from the user's description. Reply with a first line `LABEL: <short label>`, then the snippet text (one or more lines). Where an input varies, use a {{name}} placeholder. No explanation, no markdown, no code fences. The snippet is shown to the user for review and is not run automatically."

    /// `LABEL: x` first line + body. Without that line the label is the body's first line. Fences are dropped.
    public static func parseSnippet(_ reply: String) -> (label: String, text: String)? {
        var lines = reply.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline).map(String.init)
        while let f = lines.first, f.trimmingCharacters(in: .whitespaces).isEmpty { lines.removeFirst() }
        var label = ""
        if let f = lines.first?.trimmingCharacters(in: .whitespaces), f.uppercased().hasPrefix("LABEL:") {
            label = String(f.dropFirst(6)).trimmingCharacters(in: .whitespaces)
            lines.removeFirst()
        }
        let body = lines.filter { !$0.trimmingCharacters(in: .whitespaces).hasPrefix("```") }
            .joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !body.isEmpty else { return nil }
        if label.isEmpty {
            let first = body.split(whereSeparator: \.isNewline).first.map { $0.trimmingCharacters(in: .whitespaces) } ?? body
            label = String(first.prefix(40))
        }
        return (label, body)
    }

    /// Throws `ChatError.api` when the model returns no snippet. Only the request is sent.
    public static func snippet(request: String, client: ChatClient) async throws -> (label: String, text: String) {
        var reply = ""
        let messages = [ChatMessage(role: .system, content: snippetSystem), ChatMessage(role: .user, content: request)]
        for try await event in client.stream(messages: messages) {
            if case .text(let t) = event { reply += t }
        }
        guard let r = parseSnippet(reply) else { throw ChatError.api("The model returned no snippet") }
        return r
    }
}
