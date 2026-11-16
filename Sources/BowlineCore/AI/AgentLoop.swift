import Foundation

public protocol ChatClient: Sendable {
    func stream(messages: [ChatMessage]) -> AsyncThrowingStream<ChatEvent, Error>
}

public struct CommandOutcome: Equatable, Sendable {
    public var output: String
    public var exitCode: Int32?
    public var truncated: Bool
    public var timedOut: Bool

    public init(output: String, exitCode: Int32?, truncated: Bool = false, timedOut: Bool = false) {
        self.output = output
        self.exitCode = exitCode
        self.truncated = truncated
        self.timedOut = timedOut
    }
}

/// The terminal the agent types into.
public protocol CommandExecutor: Sendable {
    /// Runs one command and returns within `timeout` (`timedOut: true` if it hasn't finished by then). Throws when
    /// it can't type it; the error's description is shown and told to the model.
    func run(_ command: String, timeout: Duration) async throws -> CommandOutcome
    /// Ctrl-C to the command in flight.
    func interrupt() async
    var isAlive: Bool { get async }
}

public enum Approval: Sendable { case run(String), deny }  // `run` carries the possibly edited command

public enum AgentUpdate: Equatable, Sendable {
    /// A streamed text delta; consecutive deltas belong to one assistant message.
    case assistantText(String)
    case awaitingApproval(command: String)
    case ran(command: String, CommandOutcome)
    case rejected(String)
    case error(String)
    /// Sent once at the end of every `send`, however it ended.
    case finished
}

/// Chats with the model and runs its `run_command` calls, asking `approve` whenever the mode's gate says so.
/// A `send` ends when the model answers without tool calls, on an error, on a timed-out command (pause: the model is
/// told on the next `send`, since more typing would go to the still-running program), or on `stop()`.
public actor AgentLoop {
    public private(set) var messages: [ChatMessage]

    private let client: ChatClient
    private let executor: CommandExecutor
    private let mode: @Sendable () -> AIMode
    private let approve: @Sendable (String) async -> Approval
    private let timeout: Duration
    private let onUpdate: @Sendable (AgentUpdate) -> Void

    static let maxSteps = 25

    private var task: Task<Void, Never>?
    private var stopped = false
    private var commandInFlight = false
    private var approvals = 0
    private var pending: (id: Int, continuation: CheckedContinuation<Approval, Never>, asker: Task<Void, Never>)?

    public init(client: ChatClient, executor: CommandExecutor, system: String, mode: @escaping @Sendable () -> AIMode,
                approve: @escaping @Sendable (String) async -> Approval, timeout: Duration = .seconds(60),
                onUpdate: @escaping @Sendable (AgentUpdate) -> Void) {
        self.client = client
        self.executor = executor
        self.mode = mode
        self.approve = approve
        self.timeout = timeout
        self.onUpdate = onUpdate
        messages = [ChatMessage(role: .system, content: system)]
    }

    /// One `send` at a time: a call while one runs is ignored (the UI disables input while busy). End it with `stop()`;
    /// cancelling the caller's task does not.
    public func send(_ text: String) async {
        guard task == nil else { return }
        stopped = false
        // A send stopped or failed before the model answered leaves its user message last: two in a row break
        // strict chat templates, so the new text joins it.
        if let last = messages.last, last.role == .user {
            messages[messages.count - 1].content = (last.content ?? "") + "\n" + text
        } else {
            messages.append(ChatMessage(role: .user, content: text))
        }
        let t = Task { await converse() }
        task = t
        await t.value
    }

    /// Ends the current `send`: cancels the model stream, answers a pending approval with deny, and sends Ctrl-C only
    /// if a command is in flight. Idempotent; a no-op when idle.
    public func stop() async {
        guard task != nil, !stopped else { return }
        stopped = true
        task?.cancel()
        settle(nil, .deny)
        if commandInFlight { await executor.interrupt() }
    }

    private func converse() async {
        defer {
            task = nil  // before .finished, so a send triggered by it isn't ignored
            onUpdate(.finished)
        }
        for _ in 0..<Self.maxSteps {
            guard !stopped, let calls = await reply(), !calls.isEmpty, await answer(calls) else { return }
        }
        onUpdate(.error("Stopped after \(Self.maxSteps) steps"))
    }

    /// Streams one model turn into `messages`; its tool calls, or nil when the send must end.
    private func reply() async -> [ToolCall]? {
        var text = "", calls: [ToolCall] = []
        do {
            for try await event in client.stream(messages: messages) {
                if stopped { break }
                switch event {
                case .text(let t):
                    text += t
                    onUpdate(.assistantText(t))
                case .toolCalls(let c):
                    calls += c
                }
            }
        } catch {
            if !stopped { onUpdate(.error(Self.describe(error))) }
            return nil
        }
        // A cancelled stream ends without throwing: what it delivered must not run.
        if stopped { return nil }
        let base = messages.count
        calls = calls.enumerated().map { i, c in
            var c = c
            if c.id.isEmpty { c.id = "call_\(base)_\(i)" }  // a tool reply needs a non-empty tool_call_id
            // Echoing broken JSON back would make strict providers reject every later request.
            if (try? JSONSerialization.jsonObject(with: Data(c.arguments.utf8))) as? [String: Any] == nil { c.arguments = "{}" }
            return c
        }
        if !text.isEmpty || !calls.isEmpty {
            messages.append(ChatMessage(role: .assistant, content: text.isEmpty ? nil : text, toolCalls: calls))
        }
        return calls
    }

    /// Gives every call a tool reply, in order; false when the send must end.
    private func answer(_ calls: [ToolCall]) async -> Bool {
        var halt: String?
        for call in calls {
            var text = "not run: \(halt ?? "")"
            if halt == nil { (text, halt) = await handle(call) }
            messages.append(ChatMessage(role: .tool, content: text, toolCallID: call.id))
        }
        return halt == nil
    }

    private static let stoppedReason = "the user stopped the agent"

    /// The tool reply for one call, and why the send must end (nil to carry on). `stopped` is re-checked after
    /// every await, since `stop()` can run on this actor at each one.
    private func handle(_ call: ToolCall) async -> (String, halt: String?) {
        guard call.name == "run_command" else {
            return ("error: unknown tool \"\(call.name)\"; the only tool is run_command", nil)
        }
        guard let proposed = call.command, !proposed.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return (#"error: invalid arguments, expected {"command": "<one-line shell command>"}"#, nil)
        }
        let verdict = ShellPolicy.classify(proposed)
        if case .rejected(let reason) = verdict {
            onUpdate(.rejected(reason))
            return ("rejected: \(reason)", nil)
        }
        // Before the gate, so reading the mode is the last thing before typing when nothing asks: a switch to Ask
        // during this await still asks.
        let alive = await executor.isAlive
        if stopped { return ("not run: \(Self.stoppedReason)", Self.stoppedReason) }
        guard alive else {
            let dead = "The terminal session has ended"
            onUpdate(.error(dead))
            return ("not run: \(dead)", dead)
        }

        var command = proposed
        if mode().gate(for: verdict) == .ask {
            onUpdate(.awaitingApproval(command: proposed))
            let answer = await approval(for: proposed)
            if stopped { return ("not run: \(Self.stoppedReason)", Self.stoppedReason) }
            guard case .run(let approved) = answer else { return ("user denied this command", nil) }
            // An edit is explicit approval of the new text, but never of text the policy refuses in every mode.
            if case .rejected(let reason) = ShellPolicy.classify(approved) {
                onUpdate(.rejected(reason))
                return ("edited command rejected: \(reason)", nil)
            }
            command = approved
        }

        commandInFlight = true
        defer { commandInFlight = false }
        let outcome: CommandOutcome
        do {
            outcome = try await executor.run(command, timeout: timeout)
        } catch {
            if stopped { return ("interrupted: \(Self.stoppedReason)", Self.stoppedReason) }
            let failure = "Running the command failed: \(error.localizedDescription)"
            onUpdate(.error(failure))
            return ("error: \(failure)", failure)
        }
        onUpdate(.ran(command: command, outcome))

        var lines: [String] = []
        if command != proposed { lines.append("The user edited the command; this ran instead: \(command)") }
        if outcome.timedOut {
            lines.append("No result within \(timeout): the command may still be running (no exit code). "
                + "Nothing else runs until the user replies.")
        } else if let code = outcome.exitCode {
            lines.append("Exit code: \(code)")
        }
        if outcome.truncated { lines.append("[output truncated: only the last part is shown]") }
        lines.append(outcome.output.isEmpty ? "(no output)" : outcome.output)
        let halt = outcome.timedOut ? "the previous command may still be running" : stopped ? Self.stoppedReason : nil
        return (lines.joined(separator: "\n"), halt)
    }

    /// Asks `approve` in its own task, so `stop()` can answer deny without waiting for the UI.
    private func approval(for command: String) async -> Approval {
        approvals += 1
        let id = approvals
        return await withCheckedContinuation { c in
            let asker = Task { [approve] in
                let answer = await approve(command)
                self.settle(id, answer)  // the task inherits this actor
            }
            pending = (id, c, asker)
        }
    }

    /// Resumes approval `id` if it is still the pending one (nil: whichever is pending). A late answer from an old
    /// card never reaches a newer approval.
    private func settle(_ id: Int?, _ answer: Approval) {
        guard let p = pending, id == nil || id == p.id else { return }
        pending = nil
        p.asker.cancel()
        p.continuation.resume(returning: answer)
    }

    static func describe(_ error: any Error) -> String {
        switch error {
        case ChatError.http(let code) where code == 401 || code == 403:
            "Authentication failed (\(code)): check the API key"
        case ChatError.http(404):
            "Not found (404): check the base URL and the model name"
        case ChatError.http(429):
            "Rate limited by the provider (429): wait a moment and try again"
        case ChatError.http(let code) where code == 400 || code == 422:
            "The provider rejected the request (\(code)): check the model name; the model may not support tool calling"
        case ChatError.http(let code):
            "The provider returned HTTP \(code)"
        case ChatError.api(let message) where message.localizedCaseInsensitiveContains("tool"):
            "Provider error: \(message) (the model may not support tool calling)"
        case ChatError.api(let message):
            "Provider error: \(message)"
        case ChatError.truncatedStream:
            "The response was cut off before it finished: check the connection and try again"
        case let e as URLError:
            "Network error: \(e.localizedDescription)"
        default:
            error.localizedDescription
        }
    }
}
