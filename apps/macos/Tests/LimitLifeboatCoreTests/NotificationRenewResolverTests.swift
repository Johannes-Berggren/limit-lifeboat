import XCTest
@testable import LimitLifeboatCore

final class NotificationRenewResolverTests: XCTestCase {
    /// The common case: an inactive saved login the server refused. Renew
    /// signs it in again and leaves the active account alone.
    func testRefusedInactiveLoginRenewsWithoutSwitching() {
        XCTAssertEqual(
            NotificationRenewResolver.resolve(
                profileExists: true,
                isActiveCLI: false,
                rowActions: [.renew]
            ),
            .renew(activate: false)
        )
    }

    /// The account became active since the notification was posted, so its
    /// login is the CLI's own: renewing it keeps it active.
    func testAccountThatBecameActiveRenewsInPlace() {
        XCTAssertEqual(
            NotificationRenewResolver.resolve(
                profileExists: true,
                isActiveCLI: true,
                rowActions: [.login]
            ),
            .renew(activate: true)
        )
    }

    /// The saved copy is gone or now shares the active login: the only way back
    /// is a login that switches accounts, which a notification must not start.
    func testInactiveLoginThatNowNeedsASwitchOpensTheMenu() {
        XCTAssertEqual(
            NotificationRenewResolver.resolve(
                profileExists: true,
                isActiveCLI: false,
                rowActions: [.login]
            ),
            .showAccount
        )
        XCTAssertEqual(
            NotificationRenewResolver.resolve(
                profileExists: true,
                isActiveCLI: false,
                rowActions: [.switchCLI]
            ),
            .showAccount
        )
        XCTAssertEqual(
            NotificationRenewResolver.resolve(
                profileExists: true,
                isActiveCLI: false,
                rowActions: [.authorize(source: .savedAccount)]
            ),
            .showAccount
        )
    }

    func testRenewedOrRemovedAccountNeedsNothing() {
        XCTAssertEqual(
            NotificationRenewResolver.resolve(
                profileExists: true,
                isActiveCLI: false,
                rowActions: []
            ),
            .noLongerNeeded
        )
        XCTAssertEqual(
            NotificationRenewResolver.resolve(
                profileExists: true,
                isActiveCLI: false,
                rowActions: [.retry]
            ),
            .noLongerNeeded
        )
        XCTAssertEqual(
            NotificationRenewResolver.resolve(
                profileExists: false,
                isActiveCLI: false,
                rowActions: [.renew]
            ),
            .noLongerNeeded
        )
    }
}
