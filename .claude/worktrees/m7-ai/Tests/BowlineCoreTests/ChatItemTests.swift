import Testing
@testable import BowlineCore

@Test func transcriptGrowsOneAssistantEntryAndMapsUpdates() {
    let df = CommandOutcome(output: "/dev/disk1 10%", exitCode: 0)
    var items = [ChatItem(.user("disk usage?"))]
    let updates: [AgentUpdate] = [
        .assistantText("Check"), .assistantText("ing."), .awaitingApproval(command: "df -h"), .ran(command: "df -h", df),
        .assistantText("10% used."), .rejected("bad"), .error("boom"), .finished,
    ]
    for update in updates { items.apply(update) }
    #expect(items.map(\.kind) == [
        .user("disk usage?"), .assistant("Checking."), .command("df -h", df), .assistant("10% used."),
        .notice("Command refused: bad"), .notice("boom"),
    ])
}
