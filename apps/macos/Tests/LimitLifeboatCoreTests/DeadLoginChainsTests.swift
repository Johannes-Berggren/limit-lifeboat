import XCTest
@testable import LimitLifeboatCore

final class DeadLoginChainsTests: XCTestCase {
    private let profile = UUID()
    private let refused = String(repeating: "a", count: 64)
    private let renewed = String(repeating: "b", count: 64)

    func testMarksOnceAndAppliesWhileTheProfileHoldsThatGeneration() {
        var chains = DeadLoginChains()

        XCTAssertTrue(chains.markDead(profileID: profile, chainFingerprint: refused, loss: .refused))
        XCTAssertFalse(chains.markDead(profileID: profile, chainFingerprint: refused, loss: .refused))
        XCTAssertEqual(chains.loss(profileID: profile, currentChainFingerprint: refused), .refused)
    }

    func testTheFirstReasonForAGenerationStands() {
        var chains = DeadLoginChains()
        chains.markDead(profileID: profile, chainFingerprint: refused, loss: .expired)

        // Same generation again: not news, so the user is not told twice.
        XCTAssertFalse(chains.markDead(profileID: profile, chainFingerprint: refused, loss: .refused))
        XCTAssertEqual(chains.loss(profileID: profile, currentChainFingerprint: refused), .expired)
    }

    func testANewGenerationClearsTheMark() {
        var chains = DeadLoginChains()
        chains.markDead(profileID: profile, chainFingerprint: refused, loss: .refused)

        XCTAssertNil(chains.loss(profileID: profile, currentChainFingerprint: renewed))
        XCTAssertTrue(chains.isEmpty)
        // A later loss of the new generation is news again.
        XCTAssertTrue(chains.markDead(profileID: profile, chainFingerprint: renewed, loss: .expired))
    }

    func testAnUnreadableStoredCopyKeepsTheMarkButDoesNotBlock() {
        var chains = DeadLoginChains()
        chains.markDead(profileID: profile, chainFingerprint: refused, loss: .refused)

        XCTAssertNil(chains.loss(profileID: profile, currentChainFingerprint: nil))
        XCTAssertEqual(chains.loss(profileID: profile, currentChainFingerprint: refused), .refused)
    }

    func testIgnoresMissingFingerprints() {
        var chains = DeadLoginChains()
        XCTAssertFalse(chains.markDead(profileID: profile, chainFingerprint: nil, loss: .refused))
        XCTAssertFalse(chains.markDead(profileID: profile, chainFingerprint: "", loss: .expired))
        XCTAssertTrue(chains.isEmpty)
    }

    func testPersistsTheReasonAndOnlyAShortPrefixAndRoundTrips() {
        var chains = DeadLoginChains()
        chains.markDead(profileID: profile, chainFingerprint: refused, loss: .expired)

        let plist = chains.propertyList
        XCTAssertEqual(plist[profile.uuidString], "expired:" + String(refused.prefix(32)))

        var restored = DeadLoginChains(propertyList: plist)
        XCTAssertEqual(restored, chains)
        XCTAssertEqual(restored.loss(profileID: profile, currentChainFingerprint: refused), .expired)
    }

    func testReadsABareChainPrefixAsARefusal() {
        // The first builds stored the chain prefix alone; only refusals were
        // recorded then.
        var restored = DeadLoginChains(propertyList: [
            profile.uuidString: String(refused.prefix(32))
        ])
        XCTAssertEqual(restored.loss(profileID: profile, currentChainFingerprint: refused), .refused)
    }

    func testDropsMalformedPersistedEntries() {
        let restored = DeadLoginChains(propertyList: [
            "not-a-uuid": "abc",
            UUID().uuidString: 42,
            UUID().uuidString: "",
            UUID().uuidString: "forgotten:abc",
            UUID().uuidString: "expired:"
        ])
        XCTAssertTrue(restored.isEmpty)
    }

    func testForget() {
        var chains = DeadLoginChains()
        chains.markDead(profileID: profile, chainFingerprint: refused, loss: .refused)
        chains.forget(profileID: profile)
        XCTAssertTrue(chains.isEmpty)
    }

    func testARefusalOrAnExpiryIsALostLoginAndNothingElseIs() {
        XCTAssertEqual(ClaudeLoginLossPolicy.loss(after:
            .refreshFailed(ClaudeOAuthError.refreshRejected(
                status: 400,
                body: #"{"error":"invalid_grant"}"#
            ))
        ), .refused)
        XCTAssertEqual(ClaudeLoginLossPolicy.loss(after:
            .refreshFailed(ClaudeOAuthError.refreshTokenExpired)
        ), .expired)
        XCTAssertNil(ClaudeLoginLossPolicy.loss(after:
            .refreshFailed(ClaudeOAuthError.refreshRejected(status: 500, body: "oops"))
        ))
        XCTAssertNil(ClaudeLoginLossPolicy.loss(after:
            .refreshFailed(ClaudeOAuthError.network(URLError(.timedOut)))
        ))
        XCTAssertNil(ClaudeLoginLossPolicy.loss(after:
            .refreshFailed(ClaudeOAuthError.missingRefreshToken)
        ))
        XCTAssertNil(ClaudeLoginLossPolicy.loss(after: .unauthorized))
        XCTAssertNil(ClaudeLoginLossPolicy.loss(after: .interactiveRefreshRequired))
    }
}
