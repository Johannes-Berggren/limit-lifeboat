import Foundation
@testable import LimitLifeboat
import LimitLifeboatAppWorkflows
import UserNotifications
import XCTest

final class NotificationDeliveryTests: XCTestCase {
    private func delivery(
        _ status: UNAuthorizationStatus,
        alertSetting: UNNotificationSetting = .enabled,
        alertStyle: UNAlertStyle = .banner
    ) -> NotificationDelivery {
        NotificationDelivery(authorizationStatus: status, alertSetting: alertSetting, alertStyle: alertStyle)
    }

    func testReadsWhatMacOSWillDoWithANotification() {
        XCTAssertEqual(delivery(.authorized), .allowed)
        XCTAssertEqual(delivery(.authorized, alertStyle: .alert), .allowed)
        XCTAssertEqual(delivery(.provisional), .allowed)
        XCTAssertEqual(delivery(.denied), .blocked)
        XCTAssertEqual(delivery(.authorized, alertStyle: .none), .bannersOff)
        XCTAssertEqual(delivery(.authorized, alertSetting: .disabled), .bannersOff)
    }

    func testPermissionOutranksTheAlertStyle() {
        // macOS reports no alert style while notifications are off or
        // unanswered; neither is a banner preference.
        XCTAssertEqual(delivery(.denied, alertSetting: .disabled, alertStyle: .none), .blocked)
        XCTAssertEqual(delivery(.notDetermined, alertSetting: .notSupported, alertStyle: .none), .notAnswered)
    }

    func testEveryProblemHasAWarningAndAllowedHasNone() {
        for problem in [NotificationDelivery.notAnswered, .blocked, .bannersOff] {
            XCTAssertTrue(problem.needsAttention)
            XCTAssertNotNil(problem.warningTitle)
            XCTAssertNotNil(problem.warningDetail)
        }
        XCTAssertFalse(NotificationDelivery.allowed.needsAttention)
        XCTAssertNil(NotificationDelivery.allowed.warningTitle)
        XCTAssertNil(NotificationDelivery.allowed.warningDetail)
    }

    func testNoticeWaitsForAReading() {
        XCTAssertFalse(NotificationNoticeState(isDismissed: false).showsInMenu)
    }

    func testDismissedNoticeStaysAwayUntilNotificationsWorkAgain() {
        var notice = NotificationNoticeState(isDismissed: false)
        notice.record(.notAnswered)
        XCTAssertTrue(notice.showsInMenu)

        notice.dismiss()
        XCTAssertFalse(notice.showsInMenu)
        // Declining after dismissing is the same decision, not a new problem.
        notice.record(.blocked)
        XCTAssertFalse(notice.showsInMenu)

        notice.record(.allowed)
        XCTAssertFalse(notice.showsInMenu)
        notice.record(.blocked)
        XCTAssertTrue(notice.showsInMenu)
    }

    func testDismissalSurvivesARelaunchAndClearsOnceAllowed() async throws {
        let suiteName = "NotificationDeliveryTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let first = await NotificationPermissionModel(defaults: defaults) { .blocked }
        await first.refreshNow()
        await MainActor.run {
            XCTAssertTrue(first.notice.showsInMenu)
            first.dismissNotice()
        }

        let relaunched = await NotificationPermissionModel(defaults: defaults) { .blocked }
        await relaunched.refreshNow()
        await MainActor.run {
            XCTAssertFalse(relaunched.notice.showsInMenu)
            // Settings still has the state to warn about.
            XCTAssertEqual(relaunched.notice.delivery, .blocked)
        }

        let allowed = await NotificationPermissionModel(defaults: defaults) { .allowed }
        await allowed.refreshNow()

        let blockedAgain = await NotificationPermissionModel(defaults: defaults) { .blocked }
        await blockedAgain.refreshNow()
        await MainActor.run { XCTAssertTrue(blockedAgain.notice.showsInMenu) }
    }

    func testWithoutAReadingNothingIsShownOrForgotten() async throws {
        let suiteName = "NotificationDeliveryTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }
        defaults.set(true, forKey: NotificationPermissionModel.dismissedKey)

        let model = await NotificationPermissionModel(defaults: defaults) { nil }
        await model.refreshNow()
        await MainActor.run {
            XCTAssertNil(model.notice.delivery)
            XCTAssertTrue(model.notice.isDismissed)
        }
    }

    func testSystemSettingsLinkNamesTheApp() {
        XCTAssertEqual(
            NotificationPermissionModel.systemSettingsURL(bundleID: "com.limitlifeboat.app")?.absoluteString,
            "x-apple.systempreferences:com.apple.Notifications-Settings.extension?id=com.limitlifeboat.app"
        )
    }
}
