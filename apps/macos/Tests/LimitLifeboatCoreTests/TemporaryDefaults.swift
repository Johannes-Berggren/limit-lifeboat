import Foundation
import XCTest

extension XCTestCase {
    /// A settings domain for one test, stored in a temporary folder that is
    /// deleted with the test.
    ///
    /// A plain suite name would leave a file in `~/Library/Preferences` on
    /// every run: `removePersistentDomain` empties the domain, but macOS still
    /// writes the empty file back.
    func temporaryDefaultsDomain(_ name: String = "settings") throws -> String {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("LimitLifeboatTestDefaults-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        addTeardownBlock { try? FileManager.default.removeItem(at: directory) }
        return directory.appendingPathComponent(name).path
    }

    func temporaryDefaults() throws -> UserDefaults {
        try XCTUnwrap(UserDefaults(suiteName: temporaryDefaultsDomain()))
    }
}
