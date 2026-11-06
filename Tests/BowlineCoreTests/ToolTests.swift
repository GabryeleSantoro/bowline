import Foundation
import Testing
@testable import BowlineCore

@Test func runPipesStdinAndCapturesOutput() async throws {
    let r = try await Tool.run("/bin/cat", [], stdin: Data("hi".utf8), environment: [:])
    #expect(r.status == 0)
    #expect(r.stdout == "hi")
}

@Test func checkedThrowsStderr() async throws {
    let r = try await Tool.run("/bin/sh", ["-c", "echo boom >&2; exit 3"], environment: [:])
    #expect(r.status == 3)
    #expect(throws: ToolError(message: "boom")) { try r.checked() }
}

@Test func checkedReportsExitCodeWithoutStderr() async throws {
    let r = try await Tool.run("/usr/bin/false", [], environment: [:])
    #expect(throws: ToolError(message: "exit 1")) { try r.checked() }
}

@Test func askpassVariablesCarryNoSecret() {
    let v = AskpassEnv(executable: "/A", socket: "/s", token: "t").variables
    #expect(v == ["SSH_ASKPASS": "/A", "SSH_ASKPASS_REQUIRE": "force", "BOWLINE_ASKPASS_SOCK": "/s", "BOWLINE_ASKPASS_TOKEN": "t"])
}
