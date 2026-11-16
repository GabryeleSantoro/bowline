import BowlineCore
import Foundation
import Observation
import Synchronization

/// The AI tab's chat: an agent that types commands into one target terminal session. Everything that changes it goes
/// through `AppModel.ai*`, so the setters are fileprivate.
@MainActor @Observable
final class AIChat {
    struct PendingApproval: Identifiable {
        let id: UUID
        let command: String
        /// Answers the card. Only the first answer counts, so it is safe to call more than once.
        let reply: (Approval) -> Void
    }

    /// Changed only by `aiSelectTarget`, before the chat's first send: the target is locked per chat.
    fileprivate(set) var targetID: UUID?
    /// Changed only by `aiSelectMode` / `aiConfirmFull`, so Full access can't skip its confirmation.
    fileprivate(set) var mode = AIMode.ask {
        // Synchronously: the loop reads the mirror off the main actor right before it decides whether to ask.
        didSet { modeMirror.withLock { $0.mode = mode } }
    }
    fileprivate(set) var items: [ChatItem] = []
    fileprivate(set) var pendingApproval: PendingApproval?
    /// From `aiSend` to the loop's `.finished`: the loop drops a send made while one runs.
    fileprivate(set) var busy = false
    /// "Full access on <target> (tab n)" while that confirmation is up (`AppModel.aiLabel`).
    fileprivate(set) var pendingFullConfirm: String?
    /// Built at the chat's first send; observed, since it locks the target.
    fileprivate var loop: AgentLoop?
    /// What `loop` was built with: a send after a settings change starts a new loop with the new provider.
    @ObservationIgnored fileprivate var loopSettings: AISettings?

    /// `mode` for the loop, which can't wait for the main actor, and the generation it belongs to.
    fileprivate nonisolated let modeMirror = Mutex((mode: AIMode.ask, generation: 0))
    /// Bumped when the loop is dropped: what an old loop still sends (updates, approvals) is ignored, and it reads
    /// Ask, so anything it still tries goes to an approval that denies it.
    @ObservationIgnored fileprivate var generation = 0 {
        didSet { modeMirror.withLock { $0.generation = generation } }
    }
    /// One stream for every loop, so updates are applied in the order they were sent.
    fileprivate let updates: AsyncStream<(generation: Int, update: AgentUpdate)>.Continuation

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

    init() {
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

    /// The loop's approve: shows the card and waits for the user. A dropped or stopping loop is denied.
    fileprivate func approval(for command: String, generation: Int) async -> Approval {
        guard generation == self.generation, !Task.isCancelled else { return .deny }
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
        if case .deny = answer, generation == self.generation, !Task.isCancelled {
            items.append(ChatItem(.notice("Denied: \(command)")))
        }
        return answer
    }
}

extension AppModel {
    /// Running sessions in tab order: where the chat can work.
    var aiTargets: [TerminalSession] {
        tabs.flatMap(\.layout.panes).compactMap(session).filter { $0.state == .running }
    }

    /// Cleared as soon as the session closes or exits (`aiSessionEnded`), so a target is always running.
    var aiTarget: TerminalSession? { ai.targetID.flatMap(session) }

    /// "Local (tab 4)": titles repeat, so the tab (numbered like ⌘4) and the pane, in a split, tell which terminal.
    func aiLabel(_ target: TerminalSession) -> String {
        guard let t = tabs.firstIndex(where: { $0.layout.panes.contains(target.id) }),
              let n = tabOrder.firstIndex(of: .tab(tabs[t].id)) else { return target.title }
        let panes = tabs[t].layout.panes
        let pane = panes.count > 1 ? panes.firstIndex(of: target.id).map { ", pane \($0 + 1)" } ?? "" : ""
        return "\(target.title) (tab \(n + 1)\(pane))"
    }

    /// An AI command typed into the target that hasn't finished: running now, or left running by a timeout or Stop.
    var aiRunningCommand: String? { aiTarget?.aiRun?.command }

    /// That command already got a Ctrl-C (zsh then never prints the end marker): only Release is left.
    var aiTerminalInterrupted: Bool { aiTarget?.aiRun?.interrupted == true }

    /// The chat has started: a new target needs a new chat.
    var aiTargetLocked: Bool { ai.loop != nil }

    /// A provider change mid-send stops that send, which would keep posting to the old provider; the next send starts
    /// over with the new one (`aiSend`). Only the first change counts: this runs on every keystroke in Settings.
    func aiSaveSettings(_ s: AISettings) {
        let before = vault.ai
        vault.ai = vault.ai.map { s.droppingKey(movedFrom: $0) } ?? s
        if ai.busy, let used = ai.loopSettings, before?.sameProvider(as: used) == true,
           vault.ai?.sameProvider(as: used) == false {
            aiEndSend()
            ai.items.append(ChatItem(.notice("Provider changed: stopped the current task")))
        }
    }

    func aiSelectTarget(_ id: UUID?) {
        guard !aiTargetLocked, id != ai.targetID, id.map({ session($0)?.state == .running }) ?? true else { return }
        ai.targetID = id
        ai.pendingFullConfirm = nil
        if ai.mode == .full { aiSelectMode(.ask) }
    }

    /// Ask and Safe apply at once. Full access waits for `aiConfirmFull()`, which names the target.
    func aiSelectMode(_ mode: AIMode) {
        ai.pendingFullConfirm = nil
        guard mode == .full else { return ai.mode = mode }
        guard ai.mode != .full, let target = aiTarget else { return }
        ai.pendingFullConfirm = "Full access on \(aiLabel(target))"
    }

    func aiConfirmFull() {
        guard ai.pendingFullConfirm != nil, aiTarget != nil else { return }
        ai.pendingFullConfirm = nil
        ai.mode = .full
    }

    func aiCancelFull() {
        ai.pendingFullConfirm = nil
    }

    func aiSend(_ text: String) {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, !ai.busy else { return }
        guard let settings = vault.ai, !settings.model.trimmingCharacters(in: .whitespaces).isEmpty else {
            return ai.items.append(ChatItem(.notice("Configure a provider in Settings")))
        }
        guard let target = aiTarget else { return ai.items.append(ChatItem(.notice("Pick a terminal to work in"))) }
        // A fixed key, or a switch to a local model, must not keep posting to the old provider.
        if let old = ai.loopSettings, ai.loop != nil, !settings.sameProvider(as: old) {
            aiDropLoop()
            ai.items.append(ChatItem(.notice("Settings changed: the conversation with the model starts over")))
        }
        let loop = ai.loop ?? aiMakeLoop(settings, target)
        ai.items.append(ChatItem(.user(text)))
        ai.busy = true
        Task { await loop.send(text) }
    }

    /// Ends the running send. When idle after a timeout pause, sends Ctrl-C to the command still running instead, once:
    /// a second one would hit whatever the user runs there by then.
    func aiStop() {
        if ai.busy { return aiEndSend() }
        guard let target = aiTarget, let run = target.aiRun, !run.interrupted else { return }
        let executor = TerminalExecutor(session: target)
        Task { await executor.interrupt() }
    }

    /// Ends the chat and starts an empty one in the saved default mode. Full access is asked again, naming the target.
    func aiNewChat() {
        aiDropLoop()
        ai.items = []
        aiSelectMode(.ask)
        aiSelectMode(vault.ai?.defaultMode ?? .ask)
    }

    /// The user says the target is free again (zsh never prints the end marker after Ctrl-C). Not while a send runs:
    /// the command may be in flight.
    func aiReleaseTerminal() {
        guard !ai.busy else { return }
        aiTarget?.aiRun = nil
    }

    /// A session closed or exited. The target is locked per chat, so a chat working there ends.
    func aiSessionEnded(_ id: UUID) {
        guard ai.targetID == id else { return }
        aiDropLoop()
        aiSelectTarget(nil)
        ai.items.append(ChatItem(.notice("Target session closed")))
    }

    private func aiMakeLoop(_ settings: AISettings, _ target: TerminalSession) -> AgentLoop {
        let chat = ai, generation = ai.generation, updates = ai.updates
        let loop = AgentLoop(client: URLSessionChatClient(settings: settings), executor: TerminalExecutor(session: target),
                             system: AIChat.systemPrompt,
                             mode: { chat.modeMirror.withLock { $0.generation == generation ? $0.mode : .ask } },
                             approve: { await chat.approval(for: $0, generation: generation) },
                             onUpdate: { updates.yield((generation, $0)) })
        ai.loop = loop
        ai.loopSettings = settings
        return loop
    }

    /// Stops the loop and only then denies its card: denied first, the loop could still run its next command.
    private func aiEndSend() {
        guard ai.busy, let loop = ai.loop else { return }
        let card = ai.pendingApproval
        ai.pendingApproval = nil
        Task {
            await loop.stop()
            card?.reply(.deny)
        }
    }

    /// Forgets the loop, ending its send. What it still sends is ignored, so it no longer holds up sending.
    private func aiDropLoop() {
        aiEndSend()
        ai.loop = nil
        ai.generation += 1
        ai.busy = false
    }
}
