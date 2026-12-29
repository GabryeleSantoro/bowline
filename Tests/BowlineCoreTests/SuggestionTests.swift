import XCTest
@testable import BowlineCore

final class SuggestionTests: XCTestCase {
    private func e(_ c: String, _ t: Double, _ n: Int = 1) -> HistoryEntry {
        HistoryEntry(command: c, lastUsed: Date(timeIntervalSince1970: t), count: n)
    }

    func testEmptyInputReturnsNothing() {
        XCTAssertTrue(SuggestionEngine.suggest(for: "", history: [e("ls", 1)], snippets: []).isEmpty)
    }

    func testHistoryPrefixOrderedByRecencyThenCount() {
        let h = [e("git a", 1, 9), e("git b", 5, 1), e("git c", 5, 3), e("ls", 9)]
        let r = SuggestionEngine.suggest(for: "git", history: h, snippets: [])
        XCTAssertEqual(r.filter { $0.source == .history }.map(\.text), ["git c", "git b", "git a"])
    }

    func testHistoryExactMatchExcluded() {
        let r = SuggestionEngine.suggest(for: "ls", history: [e("ls", 1), e("ls -la", 2)], snippets: [])
        XCTAssertEqual(r.filter { $0.source == .history }.map(\.text), ["ls -la"])
    }

    func testSnippetMatchesLabelOrText() {
        let s = [Snippet(label: "Deploy", text: "make ship"), Snippet(label: "x", text: "run DEPLOY now")]
        let r = SuggestionEngine.suggest(for: "deploy", history: [], snippets: s)
        XCTAssertEqual(r.map(\.text), ["make ship", "run DEPLOY now"])
        XCTAssertEqual(r[0].detail, "Deploy")
        XCTAssertEqual(r[0].source, .snippet)
    }

    func testOptionsAfterCommand() {
        let r = SuggestionEngine.suggest(for: "git ", history: [], snippets: [])
        XCTAssertTrue(r.contains { $0.text == "git status" && $0.source == .option })
        let p = SuggestionEngine.suggest(for: "git st", history: [], snippets: [])
        XCTAssertTrue(p.allSatisfy { $0.text.hasPrefix("git st") })
        XCTAssertFalse(p.isEmpty)
    }

    private func options(_ input: String) -> [String] {
        SuggestionEngine.suggest(for: input, history: [], snippets: [], limit: 50).filter { $0.source == .option }.map(\.text)
    }

    func testOptionsAfterSudo() {
        XCTAssertEqual(options("sudo systemctl resta"), ["sudo systemctl restart"])
        XCTAssertTrue(options("sudo ").isEmpty)
    }

    func testOptionsOfSubcommand() {
        XCTAssertEqual(options("docker compose u"), ["docker compose up -d"])
        XCTAssertEqual(options("docker comp"), ["docker compose"])
        XCTAssertEqual(options("sudo docker compose u"), ["sudo docker compose up -d"])
        XCTAssertTrue(options("echo git ").isEmpty)
    }

    func testOptionsTableIsClean() {
        for (command, list) in OptionsTable.commands {
            XCTAssertFalse(list.isEmpty, command)
            XCTAssertEqual(Set(list).count, list.count, "\(command) repeats an option")
            for text in [command] + list { XCTAssertEqual(HistoryStore.sendable(text), text, "\(command): \(text)") }
        }
    }

    func testLimitAndSourceOrder() {
        let r = SuggestionEngine.suggest(
            for: "git ", history: [e("git zzz", 1)],
            snippets: [Snippet(label: "git ", text: "git snip")], limit: 3)
        XCTAssertEqual(r.count, 3)
        XCTAssertEqual(r.map(\.source), [.history, .snippet, .option])
    }

    func testAcceptKeepsLeadingWhitespace() {
        XCTAssertEqual(Suggestion(text: "git status", source: .history).accepted(on: " git st"), " git status")
        XCTAssertEqual(Suggestion(text: "make ship", source: .snippet).accepted(on: "  dep"), "  make ship")
        XCTAssertEqual(Suggestion(text: "ls -la", source: .option).accepted(on: "ls -"), "ls -la")
        // Paths already carry the whole typed line.
        XCTAssertEqual(Suggestion(text: " ls /etc/hosts", source: .path).accepted(on: " ls /etc/ho"), " ls /etc/hosts")
    }

    func testGateInactiveWhenFutureExpiry() {
        let now = Date(timeIntervalSince1970: 100)
        XCTAssertFalse(AutocompleteGate(disabledUntil: now + 10, sessionOff: false).isActive(now: now))
    }

    func testGateActiveAfterExpiry() {
        let now = Date(timeIntervalSince1970: 100)
        XCTAssertTrue(AutocompleteGate(disabledUntil: now - 1, sessionOff: false).isActive(now: now))
        XCTAssertTrue(AutocompleteGate(disabledUntil: nil, sessionOff: false).isActive(now: now))
    }

    func testGateSessionOff() {
        XCTAssertFalse(AutocompleteGate(disabledUntil: nil, sessionOff: true).isActive())
    }
}
