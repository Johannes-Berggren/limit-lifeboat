import XCTest
@testable import LimitLifeboatCore

final class DeadLoginChainsTests: XCTestCase {
    private let profile = UUID()
    private let refused = String(repeating: "a", count: 64)
    private let renewed = String(repeating: "b", count: 64)

    func testMarksOnceAndAppliesWhileTheProfileHoldsThatGeneration() {
        var chains = DeadLoginChains()

        XCTAssertTrue(chains.markDead(profileID: profile, chainFingerprint: refused))
        XCTAssertFalse(chains.markDead(profileID: profile, chainFingerprint: refused))
        XCTAssertTrue(chains.isDead(profileID: profile, currentChainFingerprint: refused))
    }

    func testANewGenerationClearsTheMark() {
        var chains = DeadLoginChains()
        chains.markDead(profileID: profile, chainFingerprint: refused)

        XCTAssertFalse(chains.isDead(profileID: profile, currentChainFingerprint: renewed))
        XCTAssertTrue(chains.isEmpty)
        // A later refusal of the new generation is news again.
        XCTAssertTrue(chains.markDead(profileID: profile, chainFingerprint: renewed))
    }

    func testAnUnreadableStoredCopyKeepsTheMarkButDoesNotBlock() {
        var chains = DeadLoginChains()
        chains.markDead(profileID: profile, chainFingerprint: refused)

        XCTAssertFalse(chains.isDead(profileID: profile, currentChainFingerprint: nil))
        XCTAssertTrue(chains.isDead(profileID: profile, currentChainFingerprint: refused))
    }

    func testIgnoresMissingFingerprints() {
        var chains = DeadLoginChains()
        XCTAssertFalse(chains.markDead(profileID: profile, chainFingerprint: nil))
        XCTAssertFalse(chains.markDead(profileID: profile, chainFingerprint: ""))
        XCTAssertTrue(chains.isEmpty)
    }

    func testPersistsOnlyAShortPrefixAndRoundTrips() {
        var chains = DeadLoginChains()
        chains.markDead(profileID: profile, chainFingerprint: refused)

        let plist = chains.propertyList
        XCTAssertEqual(plist[profile.uuidString]?.count, 32)

        var restored = DeadLoginChains(propertyList: plist)
        XCTAssertEqual(restored, chains)
        XCTAssertTrue(restored.isDead(profileID: profile, currentChainFingerprint: refused))
    }

    func testDropsMalformedPersistedEntries() {
        let restored = DeadLoginChains(propertyList: [
            "not-a-uuid": "abc",
            UUID().uuidString: 42,
            UUID().uuidString: ""
        ])
        XCTAssertTrue(restored.isEmpty)
    }

    func testForget() {
        var chains = DeadLoginChains()
        chains.markDead(profileID: profile, chainFingerprint: refused)
        chains.forget(profileID: profile)
        XCTAssertTrue(chains.isEmpty)
    }

    func testOnlyAServerRefusalCountsAsALostChain() {
        XCTAssertTrue(ClaudeLoginLossPolicy.serverRejectedChain(
            .refreshFailed(ClaudeOAuthError.refreshRejected(
                status: 400,
                body: #"{"error":"invalid_grant"}"#
            ))
        ))
        XCTAssertFalse(ClaudeLoginLossPolicy.serverRejectedChain(
            .refreshFailed(ClaudeOAuthError.refreshRejected(status: 500, body: "oops"))
        ))
        XCTAssertFalse(ClaudeLoginLossPolicy.serverRejectedChain(
            .refreshFailed(ClaudeOAuthError.refreshTokenExpired)
        ))
        XCTAssertFalse(ClaudeLoginLossPolicy.serverRejectedChain(
            .refreshFailed(ClaudeOAuthError.network(URLError(.timedOut)))
        ))
        XCTAssertFalse(ClaudeLoginLossPolicy.serverRejectedChain(.unauthorized))
        XCTAssertFalse(ClaudeLoginLossPolicy.serverRejectedChain(.interactiveRefreshRequired))
    }
}
