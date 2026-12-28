import XCTest
@testable import LimitLifeboat

final class SettingsNavigationTests: XCTestCase {
    func testShowsOnlyAvailableIntegrationsEvenWhenSearching() {
        let standard = SettingsPage.matching("", hasPi: true, hasTool: true, hasVault: false)
        XCTAssertEqual(standard, [.general, .notifications, .updates, .switching, .budget, .sessions,
                                  .pi, .browser, .commandLine])
        XCTAssertEqual(SettingsPage.matching("integrations", hasPi: false, hasTool: false, hasVault: true),
                       [.browser, .trustedMacs])
        XCTAssertEqual(SettingsPage.matching("integrations", hasPi: false, hasTool: true, hasVault: false),
                       [.browser, .commandLine])
    }

    func testSearchUsesPageNamesAndControlTerms() {
        func search(_ text: String) -> [SettingsPage] {
            SettingsPage.matching(text, hasPi: true, hasTool: true, hasVault: true)
        }

        XCTAssertEqual(search("  pi  FOLLOW "), [.pi])
        XCTAssertEqual(search("Save current Pi login"), [.pi])
        XCTAssertEqual(search("Keychain"), [.pi])
        XCTAssertEqual(search("online sharing"), [.trustedMacs])
        XCTAssertEqual(search("passkey"), [.trustedMacs])
        XCTAssertEqual(search("cache"), [.notifications])
        XCTAssertEqual(search("memory graph"), [.sessions])
        XCTAssertEqual(search("csv"), [.updates])
        XCTAssertEqual(search("usage history"), [.updates])
        XCTAssertEqual(search("usage curves"), [.general])
        XCTAssertEqual(search("status line"), [.commandLine])
        XCTAssertEqual(search("  "), SettingsPage.allCases)
        XCTAssertEqual(search("not a setting"), [])
    }
}
