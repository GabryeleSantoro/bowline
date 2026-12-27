import Foundation
import Testing
@testable import BowlineCore

private let s = AISettings(preset: .ollama, model: "m")
private let other = AISettings(preset: .ollama, model: "n")

/// One chat with its own scripted model and terminal.
@MainActor private struct Rig {
    let chat = AIChat()
    let api: ScriptedClient
    let term = FakeTerminal()

    init(_ replies: ScriptedClient.Reply...) {
        api = ScriptedClient(replies, fallback: .events([.text("done")]))
    }

    func go(_ text: String = "go", settings: AISettings? = s) {
        chat.send(text, settings: settings, client: { _ in api }, executor: term)
    }

    /// Sends and waits for the approval card.
    func card() async throws -> AIChat.PendingApproval {
        go()
        try await until { chat.pendingApproval != nil }
        return try #require(chat.pendingApproval)
    }

    func idle() async throws { try await until { !chat.busy } }
}

@MainActor @Suite(.timeLimit(.minutes(1)))
struct AIChatTests {
    @Test func approvedCommandRuns() async throws {
        let r = Rig(turn(call("make")))
        try await r.card().reply(.run("make"))
        try await r.idle()
        #expect(r.term.ran == ["make"])
        #expect(r.chat.items.map(\.kind) == [.user("go"), .command("make", ok), .assistant("done")])
        #expect(r.chat.pendingApproval == nil)
    }

    @Test func chatsAreIndependent() async throws {
        let a = Rig(turn(call("make a"))), b = Rig(turn(call("make b")))
        _ = try await a.card()
        let card = try await b.card()
        a.chat.stop()
        try await a.idle()
        #expect(a.chat.pendingApproval == nil)
        #expect(b.chat.busy && b.chat.pendingApproval != nil)
        card.reply(.run("make b"))
        try await b.idle()
        #expect(a.term.ran.isEmpty)
        #expect(b.term.ran == ["make b"])
    }

    @Test func disconnectDeniesPendingApproval() async throws {
        let r = Rig(turn(call("make")))
        r.chat.selectMode(.safe)
        let card = try await r.card()
        r.chat.sessionEnded()
        card.reply(.run("make"))
        #expect(!r.chat.busy && r.chat.pendingApproval == nil)
        #expect(r.chat.mode == .ask)
        #expect(r.chat.items.last?.kind == .notice("Terminal disconnected: the AI stopped"))
        // The next conversation runs to its end, and the old command still never ran.
        r.go("again")
        try await r.idle()
        #expect(r.term.ran.isEmpty)
    }

    @Test func sendAfterDisconnectStartsOver() async throws {
        let r = Rig()
        r.go("first")
        try await r.idle()
        r.chat.sessionEnded()
        r.go("second")
        try await r.idle()
        let last = try #require(r.api.requests.last)
        #expect(last.map(\.role) == [.system, .user])
        #expect(last.last?.content == "second")
        #expect(r.chat.items.first?.kind == .user("first"))
    }

    @Test func disconnectLeavesUnusedChatEmpty() {
        let r = Rig()
        r.chat.sessionEnded()
        #expect(r.chat.items.isEmpty)
    }

    @Test func fullNeedsConfirmation() {
        let c = AIChat()
        c.confirmFull()
        #expect(c.mode == .ask)
        c.selectMode(.full)
        #expect(c.mode == .ask && c.confirmingFull)
        c.cancelFull()
        #expect(c.mode == .ask && !c.confirmingFull)
        c.selectMode(.full)
        c.confirmFull()
        #expect(c.mode == .full && !c.confirmingFull)
    }

    @Test func defaultFullAsksAgainAfterNewChatAndDisconnect() {
        let c = AIChat()
        c.open(defaultMode: .full)
        c.confirmFull()
        #expect(c.mode == .full)
        c.newChat(defaultMode: .full)
        #expect(c.mode == .ask && c.confirmingFull)
        c.confirmFull()
        c.sessionEnded()
        #expect(c.mode == .ask && !c.confirmingFull)
        c.open(defaultMode: .full)
        #expect(c.mode == .ask && c.confirmingFull)
    }

    @Test func openKeepsChosenMode() {
        let c = AIChat()
        c.open(defaultMode: .ask)
        c.selectMode(.safe)
        c.open(defaultMode: .ask)
        #expect(c.mode == .safe)
    }

    /// The provider can be set up after the user picked a mode: the default then comes too late.
    @Test func lateDefaultNeverReplacesAChosenMode() {
        let c = AIChat()
        c.selectMode(.ask)
        c.open(defaultMode: .safe)
        #expect(c.mode == .ask)
    }

    @Test func lateDefaultNeverChangesAStartedChat() async throws {
        let r = Rig()
        r.go()
        r.chat.open(defaultMode: .safe)
        #expect(r.chat.mode == .ask)
        try await r.idle()
        r.chat.open(defaultMode: .full)
        #expect(!r.chat.confirmingFull)
    }

    @Test func providerChangeStopsOnlyOldProvider() async throws {
        let a = Rig(.hang([])), b = Rig(.hang([]))
        a.go()
        b.go(settings: other)
        a.chat.providerChanged(to: other)
        b.chat.providerChanged(to: other)
        try await a.idle()
        #expect(a.chat.items.last?.kind == .notice("Provider changed: the AI stopped, and the conversation with it starts over"))
        #expect(b.chat.busy)
        b.chat.stop()
        try await b.idle()
    }

    @Test func defaultModeChangeStopsNothing() async throws {
        let r = Rig(.hang([]))
        r.go()
        var saved = s
        saved.defaultMode = .safe
        r.chat.providerChanged(to: saved)
        #expect(r.chat.items.map(\.kind) == [.user("go")])
        r.chat.stop()
        try await r.idle()
    }

    /// Settings call this on every keystroke.
    @Test func providerChangeTellsOnce() async throws {
        let r = Rig(.hang([]))
        r.go()
        r.chat.providerChanged(to: other)
        r.chat.providerChanged(to: other)
        #expect(r.chat.items.count == 2)
        try await r.idle()
    }

    @Test func newApprovalUnhides() async throws {
        let r = Rig(turn(call("make")))
        r.chat.hidden = true
        let card = try await r.card()
        #expect(!r.chat.hidden)
        card.reply(.deny)
        try await r.idle()
    }

    @Test func notConfigured() {
        let r = Rig()
        r.go(settings: nil)
        #expect(r.chat.items.last?.kind == .notice("Configure a provider in Settings"))
        r.go(settings: AISettings(preset: .ollama, model: " "))
        #expect(r.chat.items.last?.kind == .notice("Configure a provider in Settings"))
        #expect(!r.chat.busy && r.api.requests.isEmpty)
    }
}
