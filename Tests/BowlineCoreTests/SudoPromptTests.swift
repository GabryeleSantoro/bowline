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
