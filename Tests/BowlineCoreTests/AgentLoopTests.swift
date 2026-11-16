import Foundation
import Synchronization
import Testing
@testable import BowlineCore

// MARK: Mocks

/// Serves one scripted reply per `stream` call (then `fallback`) and records every request.
private final class ScriptedClient: ChatClient {
    enum Reply: Sendable {
        case events([ChatEvent])
        /// Yields `after`, then throws.
        case fail(any Error, after: [ChatEvent] = [])
        /// Yields the events, then never finishes until the consumer cancels.
        case hang([ChatEvent])
    }

    private struct State {
        var replies: [Reply]
        var requests: [[ChatMessage]] = []
        var open: [AsyncThrowingStream<ChatEvent, any Error>.Continuation] = []
    }

    private let state: Mutex<State>
    private let fallback: Reply

    init(_ replies: [Reply], fallback: Reply) {
        state = Mutex(State(replies: replies))
        self.fallback = fallback
    }

    var requests: [[ChatMessage]] { state.withLock { $0.requests } }

    func stream(messages: [ChatMessage]) -> AsyncThrowingStream<ChatEvent, any Error> {
        let (stream, continuation) = AsyncThrowingStream<ChatEvent, any Error>.makeStream()
        let reply = state.withLock { s in
            s.requests.append(messages)
            return s.replies.isEmpty ? fallback : s.replies.removeFirst()
        }
        switch reply {
        case .events(let events):
            events.forEach { continuation.yield($0) }
            continuation.finish()
        case .fail(let error, let events):
            events.forEach { continuation.yield($0) }
            continuation.finish(throwing: error)
        case .hang(let events):
            events.forEach { continuation.yield($0) }
            state.withLock { $0.open.append(continuation) }
        }
        return stream
    }
}

/// Records what it was asked to run. `hold` keeps a run going until `interrupt()`, like a long command and Ctrl-C;
/// `cancelThrows` makes the held run throw instead, as a polling executor whose task is cancelled would.
private final class FakeTerminal: CommandExecutor {
    struct State {
        var ran: [String] = []
        var interrupts = 0
        var alive = true
        var outcome = ok
        var failure: (any Error)?
        var hold = false
        var cancelThrows = false
        var holdAlive = false
        var aliveCheck: CheckedContinuation<Void, Never>?
        var held: CheckedContinuation<CommandOutcome, any Error>?
    }

    let state = Mutex(State())
    var ran: [String] { state.withLock { $0.ran } }
    var interrupts: Int { state.withLock { $0.interrupts } }
    var isRunning: Bool { state.withLock { $0.held != nil } }

    func run(_ command: String, timeout: Duration) async throws -> CommandOutcome {
        let s = state.withLock { s in
            s.ran.append(command)
            return s
        }
        if let failure = s.failure { throw failure }
        guard s.hold else { return s.outcome }
        return try await withCheckedThrowingContinuation { c in state.withLock { $0.held = c } }
    }

    func interrupt() async {
        let (held, throwing) = state.withLock { s in
            s.interrupts += 1
            defer { s.held = nil }
            return (s.held, s.cancelThrows)
        }
        if throwing { held?.resume(throwing: CancellationError()) }
        else { held?.resume(returning: CommandOutcome(output: "^C", exitCode: 130)) }
    }

    var checkingAlive: Bool { state.withLock { $0.aliveCheck != nil } }

    /// With `holdAlive`, the check waits for `releaseAliveCheck()`, like a hop to the main actor that stop() can overtake.
    var isAlive: Bool {
        get async {
            if state.withLock({ $0.holdAlive }) { await withCheckedContinuation { c in state.withLock { $0.aliveCheck = c } } }
            return state.withLock { $0.alive }
        }
    }

    func releaseAliveCheck() { state.withLock { s in defer { s.aliveCheck = nil }; return s.aliveCheck }?.resume() }
}

/// Answers approvals from a script (then deny), or holds each until `release`.
private final class Approver: Sendable {
    private struct State {
        var answers: [Approval]
        var hold: Bool
        var asked: [String] = []
        var held: [CheckedContinuation<Approval, Never>] = []
    }

    private let state: Mutex<State>

    init(_ answers: [Approval], hold: Bool) { state = Mutex(State(answers: answers, hold: hold)) }

    var asked: [String] { state.withLock { $0.asked } }
    var heldCount: Int { state.withLock { $0.held.count } }

    func approve(_ command: String) async -> Approval {
        let (hold, answer) = state.withLock { s in
            s.asked.append(command)
            return (s.hold, s.answers.isEmpty ? Approval.deny : s.answers.removeFirst())
        }
        guard hold else { return answer }
        // Ignores cancellation on purpose, like a UI that is slow to drop its approval card.
        return await withCheckedContinuation { c in state.withLock { $0.held.append(c) } }
    }

    /// Answers the oldest held request.
    func release(_ answer: Approval) { state.withLock { $0.held.removeFirst() }.resume(returning: answer) }
}

private final class Log: Sendable {
    private let items = Mutex<[AgentUpdate]>([])
    func add(_ update: AgentUpdate) { items.withLock { $0.append(update) } }
    var all: [AgentUpdate] { items.withLock { $0 } }
}

private let ok = CommandOutcome(output: "ok", exitCode: 0)

private struct Rig {
    let client: ScriptedClient
    let exec: FakeTerminal
    let approver: Approver
    let log: Log
    let loop: AgentLoop

    init(_ mode: AIMode, _ replies: [ScriptedClient.Reply], approvals: [Approval] = [], holdApproval: Bool = false,
         fallback: ScriptedClient.Reply = .events([.text("done")])) {
        let client = ScriptedClient(replies, fallback: fallback), exec = FakeTerminal()
        let approver = Approver(approvals, hold: holdApproval), log = Log()
        self.client = client
        self.exec = exec
        self.approver = approver
        self.log = log
        loop = AgentLoop(client: client, executor: exec, system: "sys", mode: { mode },
                         approve: { await approver.approve($0) }, onUpdate: { log.add($0) })
    }

    func send(_ text: String = "go") async { await loop.send(text) }

    /// Tool-role replies, in transcript order.
    var replies: [String] { get async { await loop.messages.filter { $0.role == .tool }.compactMap(\.content) } }
}

private func call(_ command: String, id: String = "c1") -> ToolCall {
    let json = try! JSONSerialization.data(withJSONObject: ["command": command])
    return ToolCall(id: id, name: "run_command", arguments: String(decoding: json, as: UTF8.self))
}

private func turn(_ calls: ToolCall...) -> ScriptedClient.Reply { .events([.toolCalls(calls)]) }

/// Spins with `Task.yield` (no sleeps) until `condition` holds; throws once the suite time limit cancels a hung test.
private func until(_ condition: () -> Bool) async throws {
    while !condition() {
        try Task.checkCancellation()
        await Task.yield()
    }
}

/// Every assistant tool call gets exactly one tool reply carrying its non-empty id before the next turn, or the
/// provider rejects the next request.
private func expectValidTranscript(_ messages: [ChatMessage], sourceLocation: SourceLocation = #_sourceLocation) {
    var open: [String] = []
    for m in messages {
        switch m.role {
        case .assistant:
            #expect(open.isEmpty, sourceLocation: sourceLocation)
            open = m.toolCalls.map(\.id)
            #expect(!open.contains("") && Set(open).count == open.count, "ids \(open)", sourceLocation: sourceLocation)
        case .tool:
            #expect(m.toolCallID.map(open.contains) == true, "stray reply \(m)", sourceLocation: sourceLocation)
            open.removeAll { $0 == m.toolCallID }
        case .user, .system:
            #expect(open.isEmpty, "unanswered \(open)", sourceLocation: sourceLocation)
        }
    }
    #expect(open.isEmpty, "unanswered \(open)", sourceLocation: sourceLocation)
}

@Suite(.timeLimit(.minutes(1)))
struct AgentLoopTests {
    // MARK: Modes

    @Test func askModeRequiresApproval() async throws {
        let rig = Rig(.ask, [turn(call("ls"))], holdApproval: true)
        let sending = Task { await rig.send() }
        try await until { rig.approver.heldCount == 1 }
        #expect(rig.exec.ran.isEmpty)
        #expect(rig.log.all == [.awaitingApproval(command: "ls")])
        rig.approver.release(.run("ls"))
        await sending.value
        #expect(rig.exec.ran == ["ls"])
        #expect(rig.log.all == [.awaitingApproval(command: "ls"), .ran(command: "ls", ok), .assistantText("done"), .finished])
        expectValidTranscript(await rig.loop.messages)
    }

    @Test func safeModeRunsReadOnlyWithoutAsking() async {
        let rig = Rig(.safe, [turn(call("ls -la"))])
        await rig.send()
        #expect(rig.approver.asked.isEmpty)
        #expect(rig.exec.ran == ["ls -la"])
        #expect(rig.log.all == [.ran(command: "ls -la", ok), .assistantText("done"), .finished])
    }

    @Test func safeModeAsksForWrites() async {
        let rig = Rig(.safe, [turn(call("rm -rf x"))], approvals: [.deny])
        await rig.send()
        #expect(rig.approver.asked == ["rm -rf x"])
        #expect(rig.exec.ran.isEmpty)
    }

    @Test func fullModeNeverAsks() async {
        let rig = Rig(.full, [turn(call("rm -rf x"))])
        await rig.send()
        #expect(rig.approver.asked.isEmpty)
        #expect(rig.exec.ran == ["rm -rf x"])
    }

    @Test func denyFeedsBackToModel() async {
        let rig = Rig(.ask, [turn(call("rm x"))], approvals: [.deny])
        await rig.send()
        #expect(rig.exec.ran.isEmpty)
        let requests = rig.client.requests
        #expect(requests.count == 2)
        let reply = requests.last?.last
        #expect(reply?.role == .tool && reply?.toolCallID == "c1")
        #expect(reply?.content?.contains("user denied") == true)
        #expect(rig.log.all == [.awaitingApproval(command: "rm x"), .assistantText("done"), .finished])
    }

    @Test func editedCommandRuns() async {
        let rig = Rig(.ask, [turn(call("ls"))], approvals: [.run("ls -l")])
        await rig.send()
        #expect(rig.exec.ran == ["ls -l"])
        #expect(rig.log.all.contains(.ran(command: "ls -l", ok)))
        #expect(await rig.replies.first?.contains("ls -l") == true)
    }

    /// An edit is approval, but not of text the policy refuses in every mode (a newline would submit two commands).
    @Test func editedCommandIsStillRejectedWhenMultiline() async {
        let rig = Rig(.ask, [turn(call("ls"))], approvals: [.run("ls\nrm -rf x")])
        await rig.send()
        #expect(rig.exec.ran.isEmpty)
        #expect(rig.log.all.contains { if case .rejected = $0 { true } else { false } })
        #expect(await rig.replies.first?.hasPrefix("edited command rejected:") == true)
        #expect(rig.client.requests.count == 2)
    }

    @Test func multilineCommandRejectedInFullMode() async {
        let rig = Rig(.full, [turn(call("ls\nrm -rf x"))])
        await rig.send()
        #expect(rig.exec.ran.isEmpty)
        #expect(rig.approver.asked.isEmpty)
        guard case .rejected(let reason) = ShellPolicy.classify("ls\nrm -rf x") else { Issue.record(); return }
        #expect(rig.log.all.first == .rejected(reason))
        #expect(await rig.replies.first?.contains(reason) == true)
        #expect(rig.client.requests.count == 2)
    }

    @Test func modeIsReadPerCommand() async throws {
        let mode = Mutex(AIMode.full)
        let client = ScriptedClient([turn(call("rm a", id: "a"), call("rm b", id: "b"))], fallback: .events([]))
        let exec = FakeTerminal(), approver = Approver([], hold: false)
        let loop = AgentLoop(client: client, executor: exec, system: "sys", mode: { mode.withLock { $0 } },
                             approve: { await approver.approve($0) }, onUpdate: { _ in })
        exec.state.withLock { $0.hold = true }
        let sending = Task { await loop.send("go") }
        try await until { exec.isRunning }
        mode.withLock { $0 = .ask }  // switched while the first command runs
        await exec.interrupt()  // ends the held command
        await sending.value
        #expect(exec.ran == ["rm a"])
        #expect(approver.asked == ["rm b"])
    }

    /// The session check is an await too: a switch to Ask landing there must still ask before anything runs.
    @Test func modeSwitchDuringSessionCheckStillAsks() async throws {
        let mode = Mutex(AIMode.full)
        let client = ScriptedClient([turn(call("rm -rf x"))], fallback: .events([]))
        let exec = FakeTerminal(), approver = Approver([], hold: true)
        let loop = AgentLoop(client: client, executor: exec, system: "sys", mode: { mode.withLock { $0 } },
                             approve: { await approver.approve($0) }, onUpdate: { _ in })
        exec.state.withLock { $0.holdAlive = true }
        let sending = Task { await loop.send("go") }
        try await until { exec.checkingAlive }
        mode.withLock { $0 = .ask }
        exec.releaseAliveCheck()
        try await until { approver.heldCount == 1 }
        #expect(exec.ran.isEmpty)
        approver.release(.run("rm -rf x"))
        await sending.value
        #expect(exec.ran == ["rm -rf x"])
    }

    // MARK: Tool-call hygiene

    @Test(arguments: [#"{"comm"#, "{}", #"{"command":5}"#, #"{"command":"  "}"#, "not json", ""])
    func malformedArgumentsContinueLoop(arguments: String) async {
        let rig = Rig(.full, [.events([.toolCalls([ToolCall(id: "c1", name: "run_command", arguments: arguments)])])])
        await rig.send()
        #expect(rig.exec.ran.isEmpty)
        #expect(await rig.replies.first?.contains("invalid arguments") == true)
        #expect(rig.client.requests.count == 2)
        #expect(rig.log.all.suffix(2) == [.assistantText("done"), .finished])
        // Unparseable arguments are not echoed back, so the next request stays valid JSON for strict providers.
        let stored = await rig.loop.messages.first { $0.role == .assistant }?.toolCalls.first?.arguments ?? ""
        #expect((try? JSONSerialization.jsonObject(with: Data(stored.utf8))) is [String: Any])
        expectValidTranscript(await rig.loop.messages)
    }

    @Test func unknownToolIsReported() async {
        let rig = Rig(.full, [.events([.toolCalls([ToolCall(id: "c1", name: "write_file", arguments: #"{"command":"ls"}"#)])])])
        await rig.send()
        #expect(rig.exec.ran.isEmpty)
        #expect(await rig.replies.first?.contains("unknown tool") == true)
        #expect(rig.client.requests.count == 2)
    }

    @Test func missingToolCallIDIsSynthesized() async {
        let rig = Rig(.full, [turn(call("pwd", id: ""), call("ls", id: ""))])
        await rig.send()
        #expect(rig.exec.ran == ["pwd", "ls"])
        expectValidTranscript(await rig.loop.messages)
    }

    @Test func multipleToolCallsRunInOrder() async {
        let rig = Rig(.full, [turn(call("pwd", id: "a"), call("ls", id: "b"))])
        await rig.send()
        #expect(rig.exec.ran == ["pwd", "ls"])
        let tools = await rig.loop.messages.filter { $0.role == .tool }
        #expect(tools.map(\.toolCallID) == ["a", "b"])
        #expect(rig.client.requests.count == 2)
        expectValidTranscript(await rig.loop.messages)
    }

    // MARK: Results

    @Test func loopEndsWhenNoToolCalls() async {
        let rig = Rig(.ask, [.events([.text("Hel"), .text("lo")])])
        await rig.send("hi")
        #expect(rig.client.requests.count == 1)
        #expect(rig.log.all == [.assistantText("Hel"), .assistantText("lo"), .finished])
        #expect(await rig.loop.messages == [ChatMessage(role: .system, content: "sys"), ChatMessage(role: .user, content: "hi"),
                                            ChatMessage(role: .assistant, content: "Hello")])
    }

    @Test func outputAndExitCodeReachTheModel() async {
        let rig = Rig(.full, [turn(call("ls"))])
        rig.exec.state.withLock { $0.outcome = CommandOutcome(output: "a.txt", exitCode: 2) }
        await rig.send()
        let reply = await rig.replies.first ?? ""
        #expect(reply.contains("a.txt") && reply.contains("2"))
    }

    @Test func truncatedOutputIsNoted() async {
        let rig = Rig(.full, [turn(call("cat big.log"))])
        rig.exec.state.withLock { $0.outcome = CommandOutcome(output: "tail", exitCode: 0, truncated: true) }
        await rig.send()
        #expect(await rig.replies.first?.contains("truncated") == true)
    }

    /// Typing the next command into a program still running (a pager, a y/n prompt) is input to that program, so a
    /// timeout pauses the loop: the model learns about it on the user's next message.
    @Test func timeoutIsReportedToModel() async {
        let rig = Rig(.full, [turn(call("sleep 100", id: "a"), call("ls", id: "b"))])
        let timedOut = CommandOutcome(output: "partial", exitCode: nil, timedOut: true)
        rig.exec.state.withLock { $0.outcome = timedOut }
        await rig.send()
        #expect(rig.exec.ran == ["sleep 100"])
        #expect(rig.client.requests.count == 1)
        #expect(rig.log.all == [.ran(command: "sleep 100", timedOut), .finished])
        let replies = await rig.replies
        #expect(replies.first?.contains("may still be running") == true)
        #expect(replies.first?.contains("Exit code") == false)
        #expect(replies.last?.hasPrefix("not run:") == true)
        expectValidTranscript(await rig.loop.messages)

        await rig.send("carry on")
        #expect(rig.client.requests.last?.contains { $0.role == .tool && $0.content?.contains("may still be running") == true } == true)
    }

    // MARK: Errors

    @Test func apiErrorEmitsErrorAndStops() async {
        let rig = Rig(.full, [turn(call("ls")), .fail(ChatError.http(401))])
        await rig.send()
        #expect(rig.exec.ran == ["ls"])
        #expect(rig.client.requests.count == 2)
        #expect(rig.log.all.suffix(2) == [.error("Authentication failed (401): check the API key"), .finished])
        expectValidTranscript(await rig.loop.messages)
    }

    /// A tool call delivered by a stream that then breaks is not a finished turn: nothing runs.
    @Test func streamFailingAfterToolCallRunsNothing() async {
        let rig = Rig(.full, [.fail(ChatError.truncatedStream, after: [.toolCalls([call("rm -rf x")])])])
        await rig.send()
        #expect(rig.exec.ran.isEmpty)
        #expect(rig.client.requests.count == 1)
        #expect(rig.log.all == [.error(AgentLoop.describe(ChatError.truncatedStream)), .finished])
        expectValidTranscript(await rig.loop.messages)
    }

    @Test(arguments: [
        (ChatError.http(401) as any Error, "Authentication failed (401)"),
        (ChatError.http(404), "check the base URL and the model name"),
        (ChatError.http(400), "may not support tool calling"),
        (ChatError.api("model llama2 does not support tools"), "may not support tool calling"),
        (ChatError.api("quota exceeded"), "quota exceeded"),
        (ChatError.truncatedStream, "cut off"),
        (URLError(.cannotConnectToHost), "Network error"),
    ])
    func providerErrorsAreReadable(error: any Error, expected: String) async {
        let rig = Rig(.full, [.fail(error)])
        await rig.send()
        guard case .error(let message) = rig.log.all.first else { Issue.record("\(rig.log.all)"); return }
        #expect(message.contains(expected), "\(message)")
        #expect(rig.log.all.last == .finished)
    }

    @Test func deadSessionAbortsLoop() async {
        let rig = Rig(.full, [turn(call("ls", id: "a"), call("pwd", id: "b"))])
        rig.exec.state.withLock { $0.alive = false }
        await rig.send()
        #expect(rig.exec.ran.isEmpty)
        #expect(rig.client.requests.count == 1)
        #expect(rig.log.all == [.error("The terminal session has ended"), .finished])
        expectValidTranscript(await rig.loop.messages)
    }

    /// Like the terminal refusing to type (a previous command still running): the user and the model get the reason,
    /// not a "may still be running".
    @Test func executorFailureStops() async {
        struct NotTyped: LocalizedError {
            var errorDescription: String? { "nothing was typed: the terminal is in a full-screen program" }
        }
        let rig = Rig(.full, [turn(call("ls", id: "a"), call("pwd", id: "b"))])
        rig.exec.state.withLock { $0.failure = NotTyped() }
        await rig.send()
        #expect(rig.exec.ran == ["ls"])
        #expect(rig.client.requests.count == 1)
        let failure = "Running the command failed: nothing was typed: the terminal is in a full-screen program"
        #expect(rig.log.all == [.error(failure), .finished])
        let replies = await rig.replies
        #expect(replies.first == "error: \(failure)")
        #expect(replies.last == "not run: \(failure)")
        expectValidTranscript(await rig.loop.messages)
    }

    @Test func stepLimitStopsRunawayLoop() async {
        let rig = Rig(.full, [], fallback: turn(call("ls")))
        await rig.send()
        #expect(rig.exec.ran.count == 25)
        #expect(rig.client.requests.count == 25)
        #expect(rig.log.all.suffix(2) == [.error("Stopped after 25 steps"), .finished])
        expectValidTranscript(await rig.loop.messages)
    }

    // MARK: Stop

    /// The stream ends without an error when cancelled; its already-received tool call must neither run (Full) nor
    /// raise an approval card (Ask).
    @Test(arguments: [AIMode.full, .ask])
    func stopWhileStreamingCancels(mode: AIMode) async throws {
        let rig = Rig(mode, [.hang([.toolCalls([call("rm -rf x")])])])
        let sending = Task { await rig.send() }
        try await until { rig.client.requests.count == 1 }
        await rig.loop.stop()
        try await until { rig.log.all.last == .finished }  // fails at the time limit, not a hang
        await sending.value
        #expect(rig.exec.ran.isEmpty)
        #expect(rig.exec.interrupts == 0)
        #expect(rig.log.all == [.finished])

        await rig.send("again")
        #expect(rig.log.all == [.finished, .assistantText("done"), .finished])
        // The unanswered first message takes the new text: never two user messages in a row.
        #expect(await rig.loop.messages.map(\.role) == [.system, .user, .assistant])
        #expect(await rig.loop.messages[1].content == "go\nagain")
        expectValidTranscript(await rig.loop.messages)
    }

    /// Stop denies the pending approval without Ctrl-C; the calls after it neither ask (b) nor auto-run in Safe mode (c).
    /// A late answer from the old approval card must not approve the next send's command.
    @Test func stopWhileAwaitingApprovalDoesNotInterrupt() async throws {
        let rig = Rig(.safe, [turn(call("rm x", id: "a"), call("rm y", id: "b"), call("ls", id: "c")),
                              turn(call("rm z", id: "d"))],
                      holdApproval: true)
        let sending = Task { await rig.send() }
        try await until { rig.approver.heldCount == 1 }
        await rig.loop.stop()
        try await until { rig.log.all.last == .finished }  // fails at the time limit, not a hang
        await sending.value
        #expect(rig.exec.ran.isEmpty)
        #expect(rig.exec.interrupts == 0)
        #expect(rig.log.all == [.awaitingApproval(command: "rm x"), .finished])
        expectValidTranscript(await rig.loop.messages)

        let second = Task { await rig.send("again") }
        try await until { rig.approver.heldCount == 2 }
        rig.approver.release(.run("rm x"))  // the stale card from the first send
        rig.approver.release(.deny)
        try await until { rig.log.all.count { $0 == .finished } == 2 }
        await second.value
        #expect(rig.exec.ran.isEmpty)
        #expect(await rig.replies.contains { $0.contains("user denied") })
        expectValidTranscript(await rig.loop.messages)
    }

    @Test func stopWhileRunningInterrupts() async throws {
        let rig = Rig(.full, [turn(call("sleep 100", id: "a"), call("ls", id: "b"))])
        rig.exec.state.withLock { $0.hold = true }
        let sending = Task { await rig.send() }
        try await until { rig.exec.isRunning }
        async let first: Void = rig.loop.stop()
        async let second: Void = rig.loop.stop()
        _ = await (first, second)
        try await until { rig.log.all.last == .finished }  // fails at the time limit, not a hang
        await sending.value
        #expect(rig.exec.interrupts == 1)
        #expect(rig.exec.ran == ["sleep 100"])
        #expect(rig.client.requests.count == 1)
        #expect(rig.log.all == [.ran(command: "sleep 100", CommandOutcome(output: "^C", exitCode: 130)), .finished])
        let replies = await rig.replies
        #expect(replies.first?.contains("130") == true)
        #expect(replies.last?.hasPrefix("not run:") == true)
        expectValidTranscript(await rig.loop.messages)
    }

    /// The last await before typing: a stop that lands there must still win.
    @Test func stopWhileCheckingSessionDoesNotRun() async throws {
        let rig = Rig(.full, [turn(call("rm -rf x"))])
        rig.exec.state.withLock { $0.holdAlive = true }
        let sending = Task { await rig.send() }
        try await until { rig.exec.checkingAlive }
        await rig.loop.stop()
        rig.exec.releaseAliveCheck()
        try await until { rig.log.all.last == .finished }  // fails at the time limit, not a hang
        await sending.value
        #expect(rig.exec.ran.isEmpty)
        #expect(rig.exec.interrupts == 0)
        #expect(rig.log.all == [.finished])
        expectValidTranscript(await rig.loop.messages)
    }

    /// An executor that throws because it was stopped is a stop, not a failure to show.
    @Test func stopWhileRunningIgnoresExecutorCancellation() async throws {
        let rig = Rig(.full, [turn(call("sleep 100"))])
        rig.exec.state.withLock { $0.hold = true; $0.cancelThrows = true }
        let sending = Task { await rig.send() }
        try await until { rig.exec.isRunning }
        await rig.loop.stop()
        try await until { rig.log.all.last == .finished }  // fails at the time limit, not a hang
        await sending.value
        #expect(rig.exec.interrupts == 1)
        #expect(rig.log.all == [.finished])
        #expect(await rig.replies.first?.hasPrefix("interrupted:") == true)
        expectValidTranscript(await rig.loop.messages)
    }

    @Test func stopWhenIdleIsHarmless() async {
        let rig = Rig(.ask, [])
        await rig.loop.stop()
        await rig.send()
        await rig.loop.stop()
        #expect(rig.log.all == [.assistantText("done"), .finished])
        #expect(rig.exec.interrupts == 0)
    }
}
