import Foundation
import Observation
import Synchronization

/// One terminal's AI chat: an agent that types commands into that terminal. Each session owns one.
@MainActor @Observable
public final class AIChat {
    public struct PendingApproval: Identifiable {
        public let id: UUID
        public let command: String
        /// Answers the card. Only the first answer counts, so it is safe to call more than once.
        public let reply: (Approval) -> Void
    }

    /// Changed only by `selectMode` / `confirmFull`, so Full access can't skip its confirmation.
    public private(set) var mode = AIMode.ask {
        // Synchronously: the loop reads the mirror off the main actor right before it decides whether to ask.
        didSet { modeMirror.withLock { $0.mode = mode } }
    }
    public private(set) var items: [ChatItem] = []
    public private(set) var pendingApproval: PendingApproval?
    /// From `send` to the loop's `.finished`: the loop drops a send made while one runs.
    public private(set) var busy = false
    /// Full access was picked and waits for `confirmFull()`.
    public private(set) var confirmingFull = false
    /// The message being written. Kept here so it can't be sent to another terminal.
    public var draft = ""
    /// The user hid the card. A new approval shows it again.
    public var hidden = false

    /// The default mode was applied, or the user got there first by picking a mode or sending: a default that comes late
    /// must not loosen a chat in use. A new chat or a disconnect asks for it again.
    @ObservationIgnored private var opened = false
    /// Built at the first send.
    @ObservationIgnored private var loop: AgentLoop?
    /// What `loop` was built with: a send after a settings change starts a new loop with the new provider.
    @ObservationIgnored private var loopSettings: AISettings?

    /// `mode` for the loop, which can't wait for the main actor, and the generation it belongs to.
    private nonisolated let modeMirror = Mutex((mode: AIMode.ask, generation: 0))
    /// Bumped when the loop is dropped: what an old loop still sends (updates, approvals) is ignored, and it reads
    /// Ask, so anything it still tries goes to an approval that denies it.
    @ObservationIgnored private var generation = 0 {
        didSet { modeMirror.withLock { $0.generation = generation } }
    }
    /// One stream for every loop, so updates are applied in the order they were sent.
    private let updates: AsyncStream<(generation: Int, update: AgentUpdate)>.Continuation

    static let systemPrompt = """
        You are operating a shell in the user's terminal: their Mac, or a server reached over SSH. Your one tool, \
        run_command, types a command into that terminal, waits for it to finish and returns its output and exit code. \
        The user watches every command run and may have to approve it first.

        - The operating system and shell are unknown. When they matter, find out first with a read-only command such \
        as `uname -a`.
        - Commands must be a single line. Prefer small, non-interactive commands, one step at a time, and check each \
        result before going on.
        - Avoid interactive programs (vim, less, top) and anything that prompts (ssh or sudo passwords, y/n \
        questions): they hang until the user steps in.
        - If the user denies a command, don't retry it: ask what they would like instead.
        - When you are done, report the result briefly.
        """

    public init() {
        let (stream, sink) = AsyncStream.makeStream(of: (generation: Int, update: AgentUpdate).self)
        updates = sink
        Task { [weak self] in
            for await (generation, update) in stream {
                guard let self else { return }
                guard generation == self.generation else { continue }
                if update == .finished {
                    busy = false
                    pendingApproval?.reply(.deny)
                } else {
                    items.apply(update)
                }
            }
        }
    }

    /// Without it the task above would wait on the stream for good: one chat per terminal, so they add up.
    deinit { updates.finish() }

    // MARK: Mode

    /// The user turned to this chat: starts it in the saved default mode, once.
    public func open(defaultMode: AIMode) {
        guard !opened else { return }
        selectMode(defaultMode)
    }

    /// Ask and Safe apply at once. Full access waits for `confirmFull()`.
    public func selectMode(_ mode: AIMode) {
        opened = true
        confirmingFull = mode == .full && self.mode != .full
        if mode != .full { self.mode = mode }
    }

    public func confirmFull() {
        guard confirmingFull else { return }
        confirmingFull = false
        mode = .full
    }

    public func cancelFull() { confirmingFull = false }

    // MARK: Conversation

    public func send(_ text: String, settings: AISettings?, client: (AISettings) -> any ChatClient,
                     executor: any CommandExecutor) {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, !busy else { return }
        guard let settings, !settings.model.trimmingCharacters(in: .whitespaces).isEmpty else {
            return notice("Configure a provider in Settings")
        }
        // A fixed key, or a switch to a local model, must not keep posting to the old provider.
        if let old = loopSettings, loop != nil, !settings.sameProvider(as: old) {
            dropLoop()
            notice("Settings changed: the conversation with the model starts over")
        }
        let loop = loop ?? makeLoop(settings, client(settings), executor)
        opened = true
        items.append(ChatItem(.user(text)))
        busy = true
        Task { await loop.send(text) }
    }

    /// Ends the running send. The loop stops first and only then is its card denied: denied first, the loop could still
    /// run its next command.
    public func stop() {
        guard busy, let loop else { return }
        let card = pendingApproval
        pendingApproval = nil
        Task {
            await loop.stop()
            card?.reply(.deny)
        }
    }

    /// Ends the chat and starts an empty one in the default mode. Full access is asked again.
    public func newChat(defaultMode: AIMode) {
        reset()
        items = []
        open(defaultMode: defaultMode)
    }

    /// The terminal closed or disconnected. The transcript stays; the next send starts a new conversation.
    public func sessionEnded() {
        reset()
        if !items.isEmpty { notice("Terminal disconnected: the AI stopped") }
    }

    /// A provider change mid-send stops that send, which would keep posting to the old provider; the next send starts
    /// over with the new one. Safe to call on every keystroke in Settings: only the first change stops and tells.
    public func providerChanged(to settings: AISettings?) {
        guard busy, let used = loopSettings, settings?.sameProvider(as: used) != true else { return }
        dropLoop()
        notice("Provider changed: the AI stopped, and the conversation with it starts over")
    }

    // MARK: Loop

    private func notice(_ text: String) { items.append(ChatItem(.notice(text))) }

    private func reset() {
        dropLoop()
        selectMode(.ask)
        opened = false
    }

    /// Forgets the loop, ending its send. What it still sends is ignored, so it no longer holds up sending.
    private func dropLoop() {
        stop()
        loop = nil
        generation += 1
        busy = false
    }

    private func makeLoop(_ settings: AISettings, _ client: any ChatClient, _ executor: any CommandExecutor) -> AgentLoop {
        let generation = generation, updates = updates
        // Weak: the chat owns the loop. With the chat gone, Ask and deny.
        let new = AgentLoop(client: client, executor: executor, system: Self.systemPrompt,
                            mode: { [weak self] in
                                self?.modeMirror.withLock { $0.generation == generation ? $0.mode : .ask } ?? .ask
                            },
                            approve: { [weak self] in await self?.approval(for: $0, generation: generation) ?? .deny },
                            onUpdate: { updates.yield((generation, $0)) })
        loop = new
        loopSettings = settings
        return new
    }

    /// The loop's approve: shows the card and waits for the user. A dropped or stopping loop is denied.
    private func approval(for command: String, generation: Int) async -> Approval {
        guard generation == self.generation, !Task.isCancelled else { return .deny }
        hidden = false
        let answer = await withCheckedContinuation { continuation in
            let id = UUID()
            var answered = false
            pendingApproval = PendingApproval(id: id, command: command) { [weak self] answer in
                guard !answered else { return }
                answered = true
                if self?.pendingApproval?.id == id { self?.pendingApproval = nil }
                continuation.resume(returning: answer)
            }
        }
        // The user's deny (Stop cancels this task first): the transcript shows it, and the model's next words start
        // a new entry.
        if case .deny = answer, generation == self.generation, !Task.isCancelled { notice("Denied: \(command)") }
        return answer
    }
}
