import Foundation
import Testing
@testable import BowlineCore

@Test func classifiesPrompts() {
    #expect(PromptKind.classify("root@10.0.0.1's password: ") == .password(user: "root", host: "10.0.0.1"))
    #expect(PromptKind.classify("(deploy@db.local) Password: ") == .password(user: "deploy", host: "db.local"))
    #expect(PromptKind.classify("me@corp.com@jump's password: ") == .password(user: "me@corp.com", host: "jump"))
    #expect(PromptKind.classify("Enter passphrase for key '/k': ") == .passphrase)
    #expect(PromptKind.classify("Enter passphrase for (stdin): ") == .passphrase)
    let hostKey = """
        The authenticity of host 'x (1.2.3.4)' can't be established.
        ED25519 key fingerprint is SHA256:abc.
        Are you sure you want to continue connecting (yes/no/[fingerprint])?
        """
    #expect(PromptKind.classify(hostKey) == .hostKeyConfirm)
    #expect(PromptKind.classify("(root@x) Verification code: ") == .other)
}

@Test func storedPasswordSentOnceOnly() {
    var p = AutoAnswerPolicy(connection: .init(address: "10.0.0.1", port: 22, username: "root", password: "pw"))
    #expect(p.autoAnswer(.password(user: "root", host: "10.0.0.1")) == "pw")
    #expect(p.autoAnswer(.password(user: "root", host: "10.0.0.1")) == nil)
}

@Test func noAutoAnswerForOtherHostUserOrKinds() {
    var p = AutoAnswerPolicy(connection: .init(address: "Web.Local", port: 22, username: "root", password: "pw"))
    #expect(p.autoAnswer(.password(user: "root", host: "jump")) == nil)
    #expect(p.autoAnswer(.password(user: "admin", host: "web.local")) == nil)
    #expect(p.autoAnswer(.hostKeyConfirm) == nil)
    #expect(p.autoAnswer(.other) == nil)
    #expect(p.autoAnswer(.password(user: "root", host: "web.local")) == "pw") // case-insensitive host

    var noUser = AutoAnswerPolicy(connection: .init(address: "[::1]", port: 22, username: nil, password: "pw"))
    #expect(noUser.autoAnswer(.password(user: "localuser", host: "::1")) == "pw")

    var none = AutoAnswerPolicy(connection: .init(address: "x", port: 22, username: nil, password: nil))
    #expect(none.autoAnswer(.password(user: "u", host: "x")) == nil)
}

@Test func classifiesKeyToolPrompts() {
    #expect(PromptKind.classify("Enter passphrase for \"k\" (empty for no passphrase): ") == .passphrase)
    #expect(PromptKind.classify("Enter same passphrase again: ") == .passphrase)
    #expect(PromptKind.classify("Enter passphrase for (stdin): ") == .passphrase)
    #expect(PromptKind.classify("Bad passphrase, try again for (stdin): ") == .other) // must reach the user, never loop
}

@Test func toolPolicyAnswersPassphrasesOnly() {
    var p = AutoAnswerPolicy(passphrase: "pw")
    #expect(p.autoAnswer(.passphrase) == "pw")
    #expect(p.autoAnswer(.passphrase) == "pw") // ssh-keygen asks twice when generating
    #expect(p.autoAnswer(.password(user: "a", host: "h")) == nil)
    #expect(p.autoAnswer(.other) == nil)
    var none = AutoAnswerPolicy(passphrase: nil)
    #expect(none.autoAnswer(.passphrase) == nil)
}

private func socketPath() -> String { "/tmp/bowline-test-\(UUID().uuidString.prefix(8)).sock" }

@Test func socketRoundTrip() throws {
    let path = socketPath()
    let server = try AskpassServer(path: path) { req in
        AskpassResponse(answer: req.token == "t" ? "ok:" + req.prompt : nil)
    }
    defer { server.stop() }
    #expect(try AskpassClient.request(.init(token: "t", prompt: "line1\nline2"), socketPath: path).answer == "ok:line1\nline2")
    #expect(try AskpassClient.request(.init(token: "bad", prompt: "p"), socketPath: path).answer == nil)
    let mode = try FileManager.default.attributesOfItem(atPath: path)[.posixPermissions] as? Int
    #expect(mode == 0o600)
}

@Test func clientMainExitCodes() throws {
    let path = socketPath()
    let server = try AskpassServer(path: path) { req in AskpassResponse(answer: req.prompt == "yes?" ? "yes" : nil) }
    defer { server.stop() }
    let env = ["BOWLINE_ASKPASS_SOCK": path, "BOWLINE_ASKPASS_TOKEN": "t"]
    var printed: [String] = []
    #expect(AskpassClient.main(arguments: ["Bowline", "yes?"], environment: env) { printed.append($0) } == 0)
    #expect(printed == ["yes"])
    #expect(AskpassClient.main(arguments: ["Bowline", "no?"], environment: env) { printed.append($0) } == 1)
    #expect(AskpassClient.main(arguments: ["Bowline", "x"], environment: ["BOWLINE_ASKPASS_SOCK": "/tmp/nope.sock"]) { printed.append($0) } == 1)
    #expect(printed == ["yes"])
}

@Test func stoppedServerRemovesSocket() throws {
    let path = socketPath()
    let server = try AskpassServer(path: path) { _ in AskpassResponse(answer: nil) }
    server.stop()
    #expect(!FileManager.default.fileExists(atPath: path))
}
