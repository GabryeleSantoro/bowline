import XCTest
@testable import BowlineCore

private struct StubClient: ChatClient {
    let events: [ChatEvent]
    func stream(messages: [ChatMessage]) -> AsyncThrowingStream<ChatEvent, Error> {
        AsyncThrowingStream { c in
            for e in events { c.yield(e) }
            c.finish()
        }
    }
}

final class CommandPromptTests: XCTestCase {
    func testCleanStripsFences() {
        XCTAssertEqual(CommandPrompt.clean("```bash\nfind . -size +1G\n```"), "find . -size +1G")
    }

    func testCleanTakesFirstCommandLineFromProse() {
        XCTAssertEqual(CommandPrompt.clean("\n$ ls -la\nThis lists files.\n"), "ls -la")
    }

    func testCleanKeepsPipesAndQuotes() {
        XCTAssertEqual(CommandPrompt.clean("ps aux | grep 'ssh d' | wc -l"), "ps aux | grep 'ssh d' | wc -l")
    }

    func testCleanEmptyIsNil() {
        XCTAssertNil(CommandPrompt.clean("  \n\n"))
        XCTAssertNil(CommandPrompt.clean("```\n```"))
    }

    func testGenerateConcatenatesTextEvents() async throws {
        let out = try await CommandPrompt.generate(request: "x", os: nil, shell: nil,
                                                   client: StubClient(events: [.text("```\nfind . "), .text("-size +1G\n```")]))
        XCTAssertEqual(out, "find . -size +1G")
    }

    func testMessagesMentionOSAndNoExecuteInstruction() {
        let m = CommandPrompt.messages(request: "list files", os: "Ubuntu", shell: "bash")
        XCTAssertEqual(m.map(\.role), [.system, .user])
        XCTAssertTrue(m[0].content!.contains("only one command, no explanation"))
        XCTAssertTrue(m[0].content!.contains("Ubuntu"))
        XCTAssertEqual(m[1].content, "list files")
    }

    func testSnippetParsesLabelAndBody() async throws {
        let r = try await CommandPrompt.snippet(request: "x", client: StubClient(events: [.text("LABEL: Disk usage\ndf -h")]))
        XCTAssertEqual(r.label, "Disk usage")
        XCTAssertEqual(r.text, "df -h")
    }

    func testSnippetFallsBackToFirstLineLabel() async throws {
        let r = try await CommandPrompt.snippet(request: "x", client: StubClient(events: [.text("df -h /{{path}}")]))
        XCTAssertEqual(r.label, "df -h /{{path}}")
        XCTAssertEqual(r.text, "df -h /{{path}}")
    }

    func testSnippetKeepsMultilineBody() async throws {
        let r = try await CommandPrompt.snippet(request: "x", client: StubClient(events: [.text("LABEL: Tail\ncd {{dir}}\ntail -f {{file}}\n")]))
        XCTAssertEqual(r.label, "Tail")
        XCTAssertEqual(r.text, "cd {{dir}}\ntail -f {{file}}")
    }

    func testSnippetStripsFences() async throws {
        let r = try await CommandPrompt.snippet(request: "x", client: StubClient(events: [.text("LABEL: Up\n```sh\nuptime\n```")]))
        XCTAssertEqual(r.text, "uptime")
        do { _ = try await CommandPrompt.snippet(request: "x", client: StubClient(events: [.text("  \n")])); XCTFail("expected error") } catch {}
    }
}
