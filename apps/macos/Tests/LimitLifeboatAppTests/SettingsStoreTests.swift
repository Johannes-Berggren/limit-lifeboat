import Foundation
@testable import LimitLifeboat
import XCTest

final class SettingsStoreTests: XCTestCase {
    func testCompactMenuBarPreferenceDefaultsToOffAndPersists() async throws {
        try await MainActor.run {
            let defaults = try temporaryDefaults()

            let initialStore = SettingsStore(defaults: defaults)
            XCTAssertFalse(initialStore.compactMenuBarEnabled)

            initialStore.compactMenuBarEnabled = true

            let reloadedStore = SettingsStore(defaults: defaults)
            XCTAssertTrue(reloadedStore.compactMenuBarEnabled)
        }
    }
}
