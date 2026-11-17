import XCTest
@testable import BowlineCore

final class SudoPromptTests: XCTestCase {
    func testSudoPasswordPrompts() {
        XCTAssertTrue(SudoPrompt.isPrompt("[sudo] password for bob: "))
        XCTAssertTrue(SudoPrompt.isPrompt("Password:"))
    }

    func testOrdinaryOutputFalse() {
        XCTAssertFalse(SudoPrompt.isPrompt("password.txt  notes"))
        XCTAssertFalse(SudoPrompt.isPrompt("echo Password: x"))
        XCTAssertFalse(SudoPrompt.isPrompt("bob@host:~$ echo Password:"))
    }

    func testNonEnglishNotMatchedIsFalseNotCrash() {
        XCTAssertFalse(SudoPrompt.isPrompt("[sudo] Passwort für bob: "))
        XCTAssertFalse(SudoPrompt.isPrompt("密码："))
        XCTAssertFalse(SudoPrompt.isPrompt(""))
    }
}

final class SudoArmTests: XCTestCase {
    private let pane = UUID()
    private let t0 = Date(timeIntervalSince1970: 1000)

    func testNeverArmedNeverShows() {
        var a = SudoArm()
        XCTAssertFalse(a.observe(pane: pane, promptVisible: true, at: t0))
    }

    func testPromptShowsChip() {
        var a = SudoArm()
        a.arm(pane: pane, at: t0)
        XCTAssertFalse(a.observe(pane: pane, promptVisible: false, at: t0 + 1))
        XCTAssertTrue(a.observe(pane: pane, promptVisible: true, at: t0 + 2))
        XCTAssertTrue(a.observe(pane: pane, promptVisible: true, at: t0 + 30))
    }

    func testNoPromptWithin8sDisarms() {
        var a = SudoArm()
        a.arm(pane: pane, at: t0)
        XCTAssertFalse(a.observe(pane: pane, promptVisible: false, at: t0 + 8))
        XCTAssertFalse(a.observe(pane: pane, promptVisible: true, at: t0 + 9))
    }

    func testPromptSeenThenGoneDisarms() {
        var a = SudoArm()
        a.arm(pane: pane, at: t0)
        XCTAssertTrue(a.observe(pane: pane, promptVisible: true, at: t0 + 2))
        XCTAssertFalse(a.observe(pane: pane, promptVisible: false, at: t0 + 3))
        XCTAssertFalse(a.observe(pane: pane, promptVisible: true, at: t0 + 4))
    }

    func testCapAt60s() {
        var a = SudoArm()
        a.arm(pane: pane, at: t0)
        XCTAssertTrue(a.observe(pane: pane, promptVisible: true, at: t0 + 2))
        XCTAssertTrue(a.observe(pane: pane, promptVisible: true, at: t0 + 59))
        XCTAssertFalse(a.observe(pane: pane, promptVisible: true, at: t0 + 60))
    }

    func testOtherPaneDisarms() {
        var a = SudoArm()
        a.arm(pane: pane, at: t0)
        XCTAssertFalse(a.observe(pane: UUID(), promptVisible: true, at: t0 + 1))
        XCTAssertFalse(a.observe(pane: pane, promptVisible: true, at: t0 + 2))
    }

    func testFirstPromptAfter8sDoesNotShowChip() {
        var a = SudoArm()
        a.arm(pane: pane, at: t0)
        XCTAssertFalse(a.observe(pane: pane, promptVisible: true, at: t0 + 9))
        XCTAssertFalse(a.observe(pane: pane, promptVisible: true, at: t0 + 10))
    }

    func testFirstPromptWithin8sShowsChip() {
        var a = SudoArm()
        a.arm(pane: pane, at: t0)
        XCTAssertTrue(a.observe(pane: pane, promptVisible: true, at: t0 + 3))
    }

    func testNegativeAgeDisarms() {
        var a = SudoArm()
        a.arm(pane: pane, at: t0)
        XCTAssertFalse(a.observe(pane: pane, promptVisible: true, at: t0 - 5))
        XCTAssertFalse(a.observe(pane: pane, promptVisible: true, at: t0 + 1))
    }

    func testRearmResetsTimers() {
        var a = SudoArm()
        a.arm(pane: pane, at: t0)
        XCTAssertFalse(a.observe(pane: pane, promptVisible: false, at: t0 + 70))
        a.arm(pane: pane, at: t0 + 100)
        XCTAssertTrue(a.observe(pane: pane, promptVisible: true, at: t0 + 103))
    }
}
