import CryptoKit
import XCTest
@testable import LimitLifeboat

final class LocalMacShortcutTests: XCTestCase {
    private let host = "host_office"
    private let id = UUID().uuidString
    private let suite = "LocalMacShortcutTests." + UUID().uuidString
    private lazy var defaults = UserDefaults(suiteName: suite)!
    private let support = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    private var root: URL { support.appendingPathComponent("Local Shortcuts") }
    private var directory: URL { root.appendingPathComponent(host) }
    private var file: URL { directory.appendingPathComponent(id + ".command") }
    private var key: String { "bbLocalShortcut.\(host).\(id)" }
    private let script = Data("#!/bin/sh\nexit 0\n".utf8)

    override func setUpWithError() throws {
        try FileManager.default.createDirectory(
            at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700]
        )
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: root.path)
        try script.write(to: file)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: file.path)
    }

    override func tearDownWithError() throws {
        defaults.removePersistentDomain(forName: suite)
        try FileManager.default.removeItem(at: support)
    }

    private func pin() {
        defaults.set(SHA256.hash(data: script).map { String(format: "%02x", $0) }.joined(), forKey: key)
    }

    private func resolve(host: String? = nil, id: String? = nil, provider: String = "claude") -> URL? {
        let account = MacUsageReport.Account(
            id: id ?? self.id, provider: provider, label: "../../different.command", email: "same@example.invalid",
            plan: "Plan", isActive: false, issues: [], reading: nil
        )
        return LocalMacShortcut.resolve(
            host: host ?? self.host, account: account, defaults: defaults, support: support
        )?.url
    }

    func testRequiresLocalPinForExactMachineAndMembershipRegardlessOfLabel() {
        XCTAssertNil(resolve())
        pin()
        XCTAssertEqual(resolve(), file)
        XCTAssertEqual(resolve(id: id.lowercased()), file)
        XCTAssertNil(resolve(id: UUID().uuidString))
        XCTAssertNil(resolve(host: "host_elsewhere"))
        XCTAssertNil(resolve(provider: "codex"))
        XCTAssertNil(resolve(id: "../" + id))
        XCTAssertNil(resolve(host: "host_other/../" + host))
        defaults.removeObject(forKey: key)
        XCTAssertNil(resolve())
    }

    func testChangesToContentsOrPermissionsDisableShortcut() throws {
        pin()
        XCTAssertEqual(resolve(), file)
        for target in [root, directory, file] {
            try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: target.path)
            XCTAssertNil(resolve())
            try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: target.path)
        }
        try Data("#!/bin/sh\nexit 1\n".utf8).write(to: file)
        XCTAssertNil(resolve())
    }

    func testRejectsLinksEvenWhenBytesMatch() throws {
        pin()
        let copy = support.appendingPathComponent("other.command")
        try FileManager.default.linkItem(at: file, to: copy)
        XCTAssertNil(resolve())
        try FileManager.default.removeItem(at: file)
        try FileManager.default.createSymbolicLink(at: file, withDestinationURL: copy)
        XCTAssertNil(resolve())
        try FileManager.default.removeItem(at: file)
        try FileManager.default.moveItem(at: copy, to: file)
        XCTAssertEqual(resolve(), file)
        let other = support.appendingPathComponent("elsewhere")
        try FileManager.default.moveItem(at: directory, to: other)
        try FileManager.default.createSymbolicLink(at: directory, withDestinationURL: other)
        XCTAssertNil(resolve())
    }
}
