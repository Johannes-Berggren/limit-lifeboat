import XCTest
@testable import LimitLifeboatCore

final class CLIAccountSyncPlannerTests: XCTestCase {
    private let planner = CLIAccountSyncPlanner()

    func testNilIdentityDeactivatesAll() {
        let profiles = [profile(.claude, email: "a@example.com")]
        XCTAssertEqual(planner.plan(provider: .claude, currentIdentity: nil, profiles: profiles), .deactivateAll)
    }

    func testActivatesProfileMatchingAccountID() {
        let match = profile(.codex, email: "other@example.com", accountID: "acct-1")
        let profiles = [profile(.codex, email: "first@example.com"), match]
        let identity = AccountIdentity(email: "cli@example.com", accountID: "acct-1", source: .codexIDToken)

        XCTAssertEqual(planner.plan(provider: .codex, currentIdentity: identity, profiles: profiles), .activate(match.id))
    }

    func testActivatesProfileMatchingEmailCaseInsensitively() {
        let match = profile(.claude, email: "User@Example.com")
        let profiles = [profile(.claude, email: "someone-else@example.com"), match]
        let identity = AccountIdentity(email: "user@example.com", source: .claudeCodeUsage)

        XCTAssertEqual(planner.plan(provider: .claude, currentIdentity: identity, profiles: profiles), .activate(match.id))
    }

    func testDoesNotActivateClaudeProfileWithSameEmailAndDifferentOrganizationID() {
        let team = profile(
            .claude,
            email: "user@example.com",
            accountID: "acct-1",
            organization: "Team",
            organizationID: "org-team"
        )
        let individualPlaceholder = placeholder(.claude)
        let profiles = [team, individualPlaceholder]
        let identity = AccountIdentity(
            email: "user@example.com",
            organization: "user@example.com's Organization",
            organizationID: "org-individual",
            accountID: "acct-1",
            source: .claudeCodeUsage
        )

        XCTAssertEqual(
            planner.plan(provider: .claude, currentIdentity: identity, profiles: profiles),
            .adopt(individualPlaceholder.id)
        )
    }

    func testAdoptsFirstIdentityLessProfileOfSameProvider() {
        let codexPlaceholder = placeholder(.codex)
        let claudeFirstPlaceholder = placeholder(.claude)
        let claudeSecondPlaceholder = placeholder(.claude)
        let profiles = [
            profile(.claude, email: "known@example.com"),
            codexPlaceholder,
            claudeFirstPlaceholder,
            claudeSecondPlaceholder,
        ]
        let identity = AccountIdentity(email: "new@example.com", source: .claudeCodeUsage)

        XCTAssertEqual(
            planner.plan(provider: .claude, currentIdentity: identity, profiles: profiles),
            .adopt(claudeFirstPlaceholder.id)
        )
    }

    func testCreatesWhenNoMatchAndNoPlaceholder() {
        let profiles = [profile(.claude, email: "a@example.com"), profile(.claude, email: "b@example.com")]
        let identity = AccountIdentity(email: "c@example.com", source: .claudeCodeUsage)

        XCTAssertEqual(planner.plan(provider: .claude, currentIdentity: identity, profiles: profiles), .create)
    }

    func testCredentialFingerprintWinsBeforeStaleIdentity() {
        let first = profile(.codex, email: "first@example.com")
        let second = profile(.codex, email: "second@example.com")
        let staleIdentity = AccountIdentity(email: "first@example.com", source: .codexIDToken)

        XCTAssertEqual(
            planner.plan(
                provider: .codex,
                currentIdentity: staleIdentity,
                profiles: [first, second],
                liveCredentialFingerprint: "second-fingerprint",
                storedCredentialFingerprints: [second.id: "second-fingerprint"],
                profilesWithStoredCredentials: [first.id, second.id]
            ),
            .activate(second.id)
        )
    }

    func testPopulatedPlaceholderIsNeverAdopted() {
        let populated = placeholder(.claude)
        let identity = AccountIdentity(email: "new@example.com", source: .claudeCodeUsage)

        XCTAssertEqual(
            planner.plan(
                provider: .claude,
                currentIdentity: identity,
                profiles: [populated],
                profilesWithStoredCredentials: [populated.id]
            ),
            .create
        )
    }

    func testNeverMatchesAcrossProviders() {
        let profiles = [profile(.codex, email: "same@example.com"), placeholder(.codex)]
        let identity = AccountIdentity(email: "same@example.com", source: .claudeCodeUsage)

        XCTAssertEqual(planner.plan(provider: .claude, currentIdentity: identity, profiles: profiles), .create)
    }

    func testOrganizationSimilarityAloneDoesNotActivate() {
        let sameOrg = profile(.claude, email: "colleague@example.com", organization: "Acme")
        let identity = AccountIdentity(email: "me@example.com", organization: "Acme", source: .claudeCodeUsage)

        XCTAssertEqual(planner.plan(provider: .claude, currentIdentity: identity, profiles: [sameOrg]), .create)
    }

    func testFingerprintMatchPrefersIdentityMatchingSibling() {
        // Two profiles for one Anthropic account share byte-identical stored
        // chains; a blind `.first` could activate the wrong org.
        let team = profile(.claude, email: "user@example.com", accountID: "acct-1", organization: "Team", organizationID: "org-team")
        let individual = profile(.claude, email: "user@example.com", accountID: "acct-1", organization: "Individual", organizationID: "org-individual")
        let identity = AccountIdentity(
            email: "user@example.com",
            organization: "Team",
            organizationID: "org-team",
            accountID: "acct-1",
            source: .claudeCodeUsage
        )

        XCTAssertEqual(
            planner.plan(
                provider: .claude,
                currentIdentity: identity,
                profiles: [individual, team], // individual first: blind .first would misfire
                liveCredentialFingerprint: "shared-fp",
                storedCredentialFingerprints: [individual.id: "shared-fp", team.id: "shared-fp"],
                profilesWithStoredCredentials: [individual.id, team.id]
            ),
            .activate(team.id)
        )
    }

    func testFingerprintMatchPrefersActiveSiblingWhenIdentityAmbiguous() {
        let inactive = profile(.claude, email: "user@example.com", accountID: "acct-1", organizationID: "org-a")
        var active = profile(.claude, email: "user@example.com", accountID: "acct-1", organizationID: "org-b")
        active.isActiveCLI = true
        // The live identity matches neither sibling's org.
        let identity = AccountIdentity(
            email: "user@example.com",
            organizationID: "org-c",
            accountID: "acct-1",
            source: .claudeCodeUsage
        )

        XCTAssertEqual(
            planner.plan(
                provider: .claude,
                currentIdentity: identity,
                profiles: [inactive, active], // inactive first: blind .first would misfire
                liveCredentialFingerprint: "shared-fp",
                storedCredentialFingerprints: [inactive.id: "shared-fp", active.id: "shared-fp"],
                profilesWithStoredCredentials: [inactive.id, active.id]
            ),
            .activate(active.id)
        )
    }

    // MARK: - One Anthropic account, two organizations

    /// The 11-15 sequence from a real event log: Team was live, the user
    /// switched to Individual (same account), and a Claude Code session still
    /// running under Team rewrote `~/.claude.json`. The live credential is
    /// Individual's, so the snapshot fingerprint (which covers that file) no
    /// longer matches, and the file names Team. Team must not take the login.
    func testStaleClaudeJSONCannotHandIndividualsCredentialToTeam() {
        var individual = orgProfile(org: "Individual", orgID: "org-individual")
        individual.isActiveCLI = true
        let team = orgProfile(org: "Team", orgID: "org-team")
        let staleFile = orgIdentity(org: "Team", orgID: "org-team")

        XCTAssertEqual(
            planner.plan(
                provider: .claude,
                currentIdentity: staleFile,
                profiles: [individual, team],
                liveCredentialFingerprint: "snapshot-with-team-account-fields",
                storedCredentialFingerprints: [
                    individual.id: "individual-snapshot",
                    team.id: "team-snapshot"
                ],
                liveClaudeEvidence: ClaudeCredentialEvidence(
                    refreshChainFingerprint: "individual-chain-3",
                    planKey: "max|default_claude_max_20x"
                ),
                storedClaudeEvidence: [
                    individual.id: ClaudeCredentialEvidence(
                        refreshChainFingerprint: "individual-chain-3",
                        planKey: "max|default_claude_max_20x"
                    ),
                    team.id: ClaudeCredentialEvidence(
                        refreshChainFingerprint: "team-chain-7",
                        planKey: "team|default_claude_max_5x"
                    )
                ]
            ),
            .activate(individual.id)
        )
    }

    /// Same, but Claude Code has just rotated Individual's token, so no saved
    /// generation matches yet. The plan inside the credential still says it
    /// is Individual's.
    func testFreshlyRotatedCredentialIsPlacedByItsPlanNotTheFile() {
        var individual = orgProfile(org: "Individual", orgID: "org-individual")
        individual.isActiveCLI = true
        let team = orgProfile(org: "Team", orgID: "org-team")

        XCTAssertEqual(
            planner.plan(
                provider: .claude,
                currentIdentity: orgIdentity(org: "Team", orgID: "org-team"),
                profiles: [individual, team],
                liveCredentialFingerprint: "new",
                liveClaudeEvidence: ClaudeCredentialEvidence(
                    refreshChainFingerprint: "individual-chain-4",
                    planKey: "max|default_claude_max_20x"
                ),
                storedClaudeEvidence: [
                    individual.id: ClaudeCredentialEvidence(
                        refreshChainFingerprint: "individual-chain-3",
                        planKey: "max|default_claude_max_20x"
                    ),
                    team.id: ClaudeCredentialEvidence(
                        refreshChainFingerprint: "team-chain-7",
                        planKey: "team|default_claude_max_5x"
                    )
                ]
            ),
            .activate(individual.id)
        )
    }

    /// A real terminal login to the Team organization brings a Team plan and
    /// a Team file: both agree, so Team takes it.
    func testGenuineLoginToTheOtherOrganizationStillMoves() {
        var individual = orgProfile(org: "Individual", orgID: "org-individual")
        individual.isActiveCLI = true
        let team = orgProfile(org: "Team", orgID: "org-team")

        XCTAssertEqual(
            planner.plan(
                provider: .claude,
                currentIdentity: orgIdentity(org: "Team", orgID: "org-team"),
                profiles: [individual, team],
                liveClaudeEvidence: ClaudeCredentialEvidence(
                    refreshChainFingerprint: "team-chain-new",
                    planKey: "team|default_claude_max_5x"
                ),
                storedClaudeEvidence: [
                    individual.id: ClaudeCredentialEvidence(planKey: "max|default_claude_max_20x"),
                    team.id: ClaudeCredentialEvidence(planKey: "team|default_claude_max_5x")
                ]
            ),
            .activate(team.id)
        )
    }

    /// When both organizations have the same plan the credential cannot tell
    /// them apart, and the file decides as before.
    func testIdenticalPlansFallBackToTheFile() {
        var individual = orgProfile(org: "Individual", orgID: "org-individual")
        individual.isActiveCLI = true
        let team = orgProfile(org: "Team", orgID: "org-team")
        let samePlan = ClaudeCredentialEvidence(planKey: "max|default_claude_max_20x")

        XCTAssertEqual(
            planner.plan(
                provider: .claude,
                currentIdentity: orgIdentity(org: "Team", orgID: "org-team"),
                profiles: [individual, team],
                liveClaudeEvidence: ClaudeCredentialEvidence(
                    refreshChainFingerprint: "new",
                    planKey: "max|default_claude_max_20x"
                ),
                storedClaudeEvidence: [individual.id: samePlan, team.id: samePlan]
            ),
            .activate(team.id)
        )
    }

    func testPlanEvidenceNeverOverridesADifferentAccount() {
        // Plans only arbitrate between organizations of one account.
        var other = profile(.claude, email: "other@example.com", accountID: "acct-2")
        other.isActiveCLI = true
        let target = profile(.claude, email: "user@example.com", accountID: "acct-1")

        XCTAssertEqual(
            planner.plan(
                provider: .claude,
                currentIdentity: AccountIdentity(email: "user@example.com", accountID: "acct-1", source: .claudeCodeUsage),
                profiles: [other, target],
                liveClaudeEvidence: ClaudeCredentialEvidence(planKey: "max|x"),
                storedClaudeEvidence: [other.id: ClaudeCredentialEvidence(planKey: "max|x")]
            ),
            .activate(target.id)
        )
    }

    // MARK: - Correcting a stale ~/.claude.json

    func testCorrectionDropsTheFilesIdentityAndKeepsTheOwnersAccountFields() throws {
        let individual = orgProfile(org: "Individual", orgID: "org-individual")
        let keychain = CredentialSnapshotItem(
            relativePath: "keychain/Claude Code-credentials",
            kind: .keychainJSONFields,
            contents: Data(#"{"accessToken":"a","refreshToken":"r"}"#.utf8),
            posixPermissions: nil
        )
        let staleFile = CredentialSnapshotItem(
            relativePath: ".claude.json",
            kind: .jsonFields,
            contents: Data(#"{"oauthAccount":{"organizationUuid":"org-team"}}"#.utf8),
            posixPermissions: nil,
            ownedJSONKeys: ["oauthAccount"]
        )
        let ownFile = CredentialSnapshotItem(
            relativePath: ".claude.json",
            kind: .jsonFields,
            contents: Data(#"{"oauthAccount":{"organizationUuid":"org-individual"}}"#.utf8),
            posixPermissions: nil,
            ownedJSONKeys: ["oauthAccount"]
        )
        let liveSnapshot = CredentialSnapshot(provider: .claude, items: [keychain, staleFile])
        let observation = LiveCredentialObservation(
            provider: .claude,
            isLoggedIn: true,
            identity: orgIdentity(org: "Team", orgID: "org-team"),
            credentialFingerprint: CredentialFingerprint.make(for: liveSnapshot),
            snapshot: liveSnapshot
        )

        let corrected = try XCTUnwrap(ClaudeObservationTrust.correcting(
            observation,
            owner: individual,
            ownerStoredSnapshot: CredentialSnapshot(provider: .claude, items: [keychain, ownFile])
        ))

        XCTAssertNil(corrected.identity)
        XCTAssertEqual(corrected.snapshot?.items.filter { $0.relativePath == ".claude.json" }, [ownFile])
        XCTAssertEqual(corrected.snapshot?.items.first { $0.kind == .keychainJSONFields }, keychain)
        XCTAssertEqual(
            corrected.credentialFingerprint,
            corrected.snapshot.map(CredentialFingerprint.make(for:))
        )
    }

    func testNoCorrectionWhenTheFileAgreesWithTheOwner() {
        let individual = orgProfile(org: "Individual", orgID: "org-individual")
        let observation = LiveCredentialObservation(
            provider: .claude,
            isLoggedIn: true,
            identity: orgIdentity(org: "Individual", orgID: "org-individual"),
            credentialFingerprint: "x",
            snapshot: nil
        )

        XCTAssertNil(ClaudeObservationTrust.correcting(
            observation,
            owner: individual,
            ownerStoredSnapshot: nil
        ))
    }

    func testPlanKeyComesFromTheCredentialItem() throws {
        let credentials = try XCTUnwrap(ClaudeOAuthCredentials(claudeAiOauthJSON: Data(
            #"{"accessToken":"a","refreshToken":"r","subscriptionType":"team","rateLimitTier":"default_claude_max_5x"}"#.utf8
        )))
        XCTAssertEqual(credentials.planKey, "team|default_claude_max_5x")

        let bare = try XCTUnwrap(ClaudeOAuthCredentials(claudeAiOauthJSON: Data(
            #"{"accessToken":"a","refreshToken":"r"}"#.utf8
        )))
        XCTAssertNil(bare.planKey)
    }

    private func orgProfile(org: String, orgID: String) -> AccountProfile {
        AccountProfile(
            provider: .claude,
            label: "user@example.com \(org)",
            identity: orgIdentity(org: org, orgID: orgID)
        )
    }

    private func orgIdentity(org: String, orgID: String) -> AccountIdentity {
        AccountIdentity(
            email: "user@example.com",
            organization: org,
            organizationID: orgID,
            accountID: "acct-shared",
            source: .claudeCodeUsage
        )
    }

    private func profile(
        _ provider: Provider,
        email: String,
        accountID: String? = nil,
        organization: String? = nil,
        organizationID: String? = nil
    ) -> AccountProfile {
        AccountProfile(
            provider: provider,
            label: email,
            identity: AccountIdentity(
                email: email,
                organization: organization,
                organizationID: organizationID,
                accountID: accountID,
                source: .manual
            )
        )
    }

    private func placeholder(_ provider: Provider) -> AccountProfile {
        AccountProfile(provider: provider, label: "Placeholder")
    }
}
