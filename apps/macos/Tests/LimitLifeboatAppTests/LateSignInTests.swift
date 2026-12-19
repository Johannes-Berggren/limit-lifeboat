import LimitLifeboatAppWorkflows
import XCTest

final class LateSignInTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_900_000_000)
    private let target = UUID()
    private let active = UUID()
    private let other = UUID()

    private func lateSignIn() throws -> LateSignIn {
        try XCTUnwrap(LateSignIn(profileID: target, previousActiveID: active, now: now))
    }

    /// Renew promises to keep the active account. A browser step that takes
    /// longer than the watcher waits must not break that.
    func testFinishingLateRestoresThePreviousAccount() throws {
        XCTAssertEqual(
            try lateSignIn().resolution(
                oldActiveID: active,
                newActiveID: target,
                now: now.addingTimeInterval(5 * 60)
            ),
            .restore(previousActiveID: active)
        )
    }

    /// The active account renewing its own login is not the sign-in finishing.
    func testUnchangedActiveAccountKeepsWaiting() throws {
        XCTAssertEqual(
            try lateSignIn().resolution(oldActiveID: active, newActiveID: active, now: now),
            .keepWaiting
        )
    }

    func testAnotherAccountIsTheUsersOwnChoice() throws {
        XCTAssertEqual(
            try lateSignIn().resolution(oldActiveID: active, newActiveID: other, now: now),
            .discard
        )
    }

    /// The CLI's login can clear the old credential before it writes the new
    /// one, and a reading in between sees nobody signed in.
    func testPassingThroughSignedOutStillRestores() throws {
        let late = try lateSignIn()
        XCTAssertEqual(late.resolution(oldActiveID: active, newActiveID: nil, now: now), .keepWaiting)
        XCTAssertEqual(late.resolution(oldActiveID: nil, newActiveID: nil, now: now), .keepWaiting)
        XCTAssertEqual(
            late.resolution(oldActiveID: nil, newActiveID: target, now: now),
            .restore(previousActiveID: active)
        )
    }

    func testSwitchingAwayInTheMeantimeDiscardsIt() throws {
        XCTAssertEqual(
            try lateSignIn().resolution(oldActiveID: other, newActiveID: target, now: now),
            .discard
        )
    }

    func testDeadlineEndsTheWait() throws {
        let late = try lateSignIn()
        XCTAssertEqual(
            late.resolution(
                oldActiveID: active,
                newActiveID: target,
                now: now.addingTimeInterval(LateSignIn.window)
            ),
            .discard
        )
        XCTAssertEqual(
            late.resolution(
                oldActiveID: active,
                newActiveID: target,
                now: now.addingTimeInterval(LateSignIn.window - 1)
            ),
            .restore(previousActiveID: active)
        )
    }

    func testNothingToKeepWithoutADifferentActiveAccount() {
        XCTAssertNil(LateSignIn(profileID: target, previousActiveID: nil, now: now))
        XCTAssertNil(LateSignIn(profileID: target, previousActiveID: target, now: now))
    }

    func testSignInResultSaysWhetherTheActiveAccountWasKept() {
        func result(_ status: String, activate: Bool, activeID: UUID?) -> SignInResult {
            SignInResult(
                workflowStatus: status,
                activateAfterLogin: activate,
                previousActiveID: active,
                activeID: activeID
            )
        }
        XCTAssertEqual(result("completed", activate: false, activeID: active), .keptActive)
        XCTAssertEqual(result("completed", activate: false, activeID: target), .couldNotKeepActive)
        XCTAssertEqual(result("completed", activate: true, activeID: target), .madeActive)
        XCTAssertEqual(result("timeout", activate: false, activeID: active), .timedOut)
        XCTAssertEqual(result("authorization_required", activate: false, activeID: active), .authorizationRequired)
        XCTAssertEqual(result("cancelled", activate: false, activeID: active), .cancelled)
        XCTAssertEqual(result("read_failed", activate: false, activeID: active), .failed)
    }
}
