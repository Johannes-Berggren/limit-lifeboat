import Foundation
import LimitLifeboatCore
import XCTest
@testable import LimitLifeboat

final class PiAccountsTests: XCTestCase {
    private final class Vault: CredentialStoreProtocol {
        var records: [UUID: CredentialSnapshot] = [:]
        var fail = false

        func save(snapshot: CredentialSnapshot, for id: UUID, accessMode: CredentialAccessMode) throws {
            if fail { throw CocoaError(.fileWriteNoPermission) }
            records[id] = snapshot
        }
        func loadSnapshot(for id: UUID, accessMode: CredentialAccessMode) throws -> CredentialSnapshot? { records[id] }
        func deleteSnapshot(for id: UUID, accessMode: CredentialAccessMode) throws { records[id] = nil }
        func hasSnapshot(for id: UUID, accessMode: CredentialAccessMode) throws -> Bool { records[id] != nil }
    }

    private let home = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    private var file: URL { home.appendingPathComponent(".pi/agent/auth.json") }
    private let vault = Vault()
    private let suite = UUID().uuidString
    private lazy var defaults = UserDefaults(suiteName: suite)!
    private let profiles = ["first", "second", "third"].map { name in
        AccountProfile(provider: .codex, label: name, identity: AccountIdentity(
            email: "\(name)@example.com", accountID: "shared", source: .codexIDToken
        ))
    }
    private var linked: Set<UUID> { Set(profiles.prefix(2).map(\.id)) }
    private var store: PiLoginStore { PiLoginStore(home: home, vault: vault, validate: {}) }

    override func setUpWithError() throws {
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        defaults.removePersistentDomain(forName: suite)
        try FileManager.default.removeItem(at: home)
    }

    private func write(_ name: String, refresh: String = "initial", accountId: String = "shared") throws {
        let claims: [String: Any] = [
            "https://api.openai.com/auth": ["chatgpt_account_id": "shared"],
            "https://api.openai.com/profile": ["email": "\(name)@example.com"]
        ]
        let payload = try JSONSerialization.data(withJSONObject: claims).base64EncodedString()
        let entry: [String: Any] = [
            "type": "oauth", "accountId": accountId, "access": "fixture.\(payload).test",
            "refresh": refresh, "expires": 12345
        ]
        let doc: [String: Any] = ["openai-codex": entry, "another": ["type": "api_key", "key": "other-fixture"]]
        try JSONSerialization.data(withJSONObject: doc).write(to: file)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
    }

    private func saveBoth() throws {
        for profile in profiles.prefix(2) {
            try write(profile.label)
            XCTAssertEqual(try store.inspect(profiles: profiles, linked: [], save: true), profile.id)
        }
    }

    func testSwitchPreservesRenewalsAndUnrelatedProviders() throws {
        try saveBoth()
        try write("second", refresh: "renewed")
        XCTAssertEqual(try store.activate(profiles[0].id, profiles: profiles, linked: linked), profiles[1].id)
        XCTAssertEqual(try store.activate(profiles[0].id, profiles: profiles, linked: linked), profiles[0].id)
        XCTAssertEqual(try store.activate(profiles[1].id, profiles: profiles, linked: linked), profiles[0].id)
        let bytes = try Data(contentsOf: file)
        let doc = try XCTUnwrap(JSONSerialization.jsonObject(with: bytes) as? [String: Any])
        XCTAssertEqual((doc["openai-codex"] as? [String: Any])?["refresh"] as? String, "renewed")
        XCTAssertEqual((doc["another"] as? [String: String])?["key"], "other-fixture")
        let permissions = try FileManager.default.attributesOfItem(atPath: file.path)[.posixPermissions] as? Int
        XCTAssertEqual(permissions, 0o600)
        for snapshot in vault.records.values {
            XCTAssertFalse(String(decoding: snapshot.items[0].contents, as: UTF8.self).contains("other-fixture"))
        }
    }

    func testRefusesUnknownMemberInconsistentWorkspaceAndDuplicateProfiles() throws {
        try write("unknown")
        XCTAssertThrowsError(try store.inspect(profiles: profiles, linked: [], save: true))
        try write("first", accountId: "different")
        XCTAssertThrowsError(try store.inspect(profiles: profiles, linked: [], save: true))
        try write("first")
        XCTAssertThrowsError(try store.inspect(profiles: profiles + [profiles[0]], linked: [], save: true))
        XCTAssertTrue(vault.records.isEmpty)
    }

    func testNeverOverwritesAnExternalOrMissingLogin() throws {
        try saveBoth()
        try write("third")
        let original = try Data(contentsOf: file)
        XCTAssertThrowsError(try store.activate(profiles[0].id, profiles: profiles, linked: linked))
        XCTAssertEqual(try Data(contentsOf: file), original)
        XCTAssertNil(vault.records[profiles[2].id])
        try Data("{}".utf8).write(to: file)
        XCTAssertThrowsError(try store.activate(profiles[0].id, profiles: profiles, linked: linked))
        XCTAssertEqual(try Data(contentsOf: file), Data("{}".utf8))
    }

    func testBusyUnsafeAndFailedWritesLeaveTheLiveFileAlone() throws {
        try saveBoth()
        try write("second", refresh: "fresh")
        let original = try Data(contentsOf: file)
        let lock = file.appendingPathExtension("lock")
        try FileManager.default.createDirectory(at: lock, withIntermediateDirectories: false)
        XCTAssertThrowsError(try store.activate(profiles[0].id, profiles: profiles, linked: linked))
        try FileManager.default.removeItem(at: lock)
        vault.fail = true
        XCTAssertThrowsError(try store.activate(profiles[0].id, profiles: profiles, linked: linked))
        vault.fail = false
        vault.records[profiles[0].id] = vault.records[profiles[1].id]
        XCTAssertThrowsError(try store.activate(profiles[0].id, profiles: profiles, linked: linked))
        XCTAssertEqual(try Data(contentsOf: file), original)
        let real = home.appendingPathComponent("real")
        try FileManager.default.moveItem(at: file, to: real)
        try FileManager.default.createSymbolicLink(at: file, withDestinationURL: real)
        XCTAssertThrowsError(try store.inspect(profiles: profiles, linked: [], save: true))
        XCTAssertEqual(try Data(contentsOf: real), original)
    }

    func testRefusesInsecurePermissionsAndNonOAuthData() throws {
        try write("first")
        try FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: file.path)
        XCTAssertThrowsError(try store.inspect(profiles: profiles, linked: [], save: true))
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
        for text in ["{", #"{"openai-codex":{"type":"api_key","key":"fixture"}}"#] {
            try Data(text.utf8).write(to: file)
            XCTAssertThrowsError(try store.inspect(profiles: profiles, linked: [], save: true))
            XCTAssertEqual(try Data(contentsOf: file), Data(text.utf8))
        }
        XCTAssertTrue(vault.records.isEmpty)
    }

    func testRechecksFileAtCommit() throws {
        try saveBoth()
        var checks = 0
        let racing = PiLoginStore(home: home, vault: vault) {
            checks += 1
            if checks == 2 { try self.write("third") }
        }
        XCTAssertThrowsError(try racing.activate(profiles[0].id, profiles: profiles, linked: linked))
        XCTAssertEqual(try store.inspect(profiles: profiles, linked: linked, save: false), profiles[2].id)
    }

    @MainActor
    func testSetupTracksCurrentPiLoginIndependentlyOfOtherProfiles() async throws {
        let pi = PiAccounts(store: store, defaults: defaults)
        XCTAssertEqual(pi.setupState, .needsCodex)
        pi.updateProfiles(profiles)
        XCTAssertEqual(pi.setupState, .needsLogin)
        try write("first")
        pi.refresh(save: true)
        XCTAssertEqual(pi.setupState, .ready("first"))
        try write("second")
        pi.refresh()
        XCTAssertEqual(pi.setupState, .attention(try XCTUnwrap(pi.message)))
        pi.refresh(save: true)
        XCTAssertEqual(pi.setupState, .ready("second"))
        pi.use(profiles[0].id)
        XCTAssertEqual(pi.setupState, .ready("first"))
        try pi.forget(profiles[0].id)
        XCTAssertEqual(pi.setupState, .needsLogin)
        XCTAssertEqual(pi.saved.map(\.label), ["second"])
    }

    @MainActor
    func testFailedSwitchDoesNotShowSetupCompleteForOldAccount() async throws {
        let pi = PiAccounts(store: store, defaults: defaults)
        pi.updateProfiles(profiles)
        try write("first")
        pi.refresh(save: true)
        XCTAssertNil(pi.use(profiles[1].id))
        XCTAssertEqual(pi.status?.activeAccountId, profiles[0].id)
        XCTAssertEqual(pi.setupState, .attention(PiLoginStore.Failure.notLinked.localizedDescription))
    }

    @MainActor
    func testRelaunchObservesPiSignOutAndStopsAfterForget() async throws {
        try write("first")
        let initial = PiAccounts(store: store, defaults: defaults)
        initial.updateProfiles(profiles)
        initial.refresh(save: true)
        initial.setFollowing(true)
        let pi = PiAccounts(store: store, defaults: defaults)
        pi.updateProfiles(profiles)
        XCTAssertEqual(pi.status?.activeAccountId, profiles[0].id)
        XCTAssertEqual(pi.status?.followsCodex, true)
        try Data("{}".utf8).write(to: file)
        for _ in 0..<40 where pi.status?.activeAccountId != nil {
            try await Task.sleep(for: .milliseconds(50))
        }
        XCTAssertNil(pi.status?.activeAccountId)
        XCTAssertEqual(pi.setupState, .attention(PiLoginStore.Failure.unavailable.localizedDescription))
        XCTAssertTrue(vault.records.keys.contains(profiles[0].id))
        try pi.forget(profiles[0].id)
        let unlinked = PiAccounts(store: store, defaults: defaults)
        unlinked.updateProfiles(profiles)
        XCTAssertNil(unlinked.status)
        try write("first")
        unlinked.refresh(save: true)
        XCTAssertEqual(unlinked.status?.followsCodex, false)
    }

    @MainActor
    func testOptInFollowAndForgetAreIndependentOfCodex() async throws {
        try write("first")
        var touches = 0
        let pi = PiAccounts(store: PiLoginStore(home: home, vault: vault) { touches += 1 }, defaults: defaults)
        pi.updateProfiles(profiles)
        pi.refresh()
        XCTAssertNil(pi.status)
        XCTAssertEqual(touches, 0)
        pi.refresh(save: true)
        XCTAssertEqual(pi.status?.activeAccountId, profiles[0].id)
        try write("second")
        pi.refresh()
        XCTAssertNil(pi.status?.activeAccountId)
        XCTAssertNil(vault.records[profiles[1].id])
        pi.refresh(save: true)
        XCTAssertEqual(pi.status?.followsCodex, false)
        XCTAssertNil(pi.followSwitch(to: profiles[0].id))
        XCTAssertEqual(pi.status?.activeAccountId, profiles[1].id)
        pi.setFollowing(true)
        XCTAssertNil(pi.followSwitch(to: profiles[0].id))
        XCTAssertEqual(pi.status?.activeAccountId, profiles[0].id)
        XCTAssertNotNil(pi.followSwitch(to: profiles[2].id))
        XCTAssertEqual(pi.status?.activeAccountId, profiles[0].id)
        let bytes = try Data(contentsOf: file)
        try pi.forget(profiles[1].id)
        try pi.forget(profiles[0].id)
        XCTAssertNil(pi.status)
        XCTAssertTrue(vault.records.isEmpty)
        XCTAssertEqual(try Data(contentsOf: file), bytes)
    }
}
