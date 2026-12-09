import XCTest
@testable import LimitLifeboatCore

final class ModelsTests: XCTestCase {
    func testActiveAccountOrderingIsStableWithinGroups() {
        let inactiveOne = AccountProfile(provider: .claude, label: "Inactive One")
        let active = AccountProfile(provider: .claude, label: "Active", isActiveCLI: true)
        let inactiveTwo = AccountProfile(provider: .claude, label: "Inactive Two")

        XCTAssertEqual(
            AccountProfileOrdering.activeFirst([inactiveOne, active, inactiveTwo]).map(\.id),
            [active.id, inactiveOne.id, inactiveTwo.id]
        )
    }

    func testRecommendedAccountFollowsActiveAndKeepsRemainingOrder() {
        let inactiveOne = AccountProfile(provider: .claude, label: "Inactive One")
        let active = AccountProfile(provider: .claude, label: "Active", isActiveCLI: true)
        let recommended = AccountProfile(provider: .claude, label: "Recommended")
        let inactiveTwo = AccountProfile(provider: .claude, label: "Inactive Two")

        XCTAssertEqual(
            AccountProfileOrdering.activeThenRecommended(
                [inactiveOne, recommended, active, inactiveTwo],
                recommendedID: recommended.id
            ).map(\.id),
            [active.id, recommended.id, inactiveOne.id, inactiveTwo.id]
        )
    }

    func testMissingRecommendationFallsBackToActiveFirst() {
        let inactive = AccountProfile(provider: .codex, label: "Inactive")
        let active = AccountProfile(provider: .codex, label: "Active", isActiveCLI: true)

        XCTAssertEqual(
            AccountProfileOrdering.activeThenRecommended(
                [inactive, active],
                recommendedID: UUID()
            ).map(\.id),
            [active.id, inactive.id]
        )
    }

    func testMovingProfileSwapsWithinProvider() {
        let first = AccountProfile(provider: .claude, label: "First")
        let second = AccountProfile(provider: .claude, label: "Second")
        let third = AccountProfile(provider: .claude, label: "Third")

        XCTAssertEqual(
            AccountProfileOrdering.movingProfile(second.id, up: true, in: [first, second, third]).map(\.id),
            [second.id, first.id, third.id]
        )
        XCTAssertEqual(
            AccountProfileOrdering.movingProfile(second.id, up: false, in: [first, second, third]).map(\.id),
            [first.id, third.id, second.id]
        )
    }

    func testMovingProfileSkipsOtherProviderNeighbors() {
        let claudeOne = AccountProfile(provider: .claude, label: "Claude One")
        let codex = AccountProfile(provider: .codex, label: "Codex")
        let claudeTwo = AccountProfile(provider: .claude, label: "Claude Two")

        let reordered = AccountProfileOrdering.movingProfile(
            claudeTwo.id,
            up: true,
            in: [claudeOne, codex, claudeTwo]
        )

        // Claude Two swaps with Claude One, not the Codex account between them.
        XCTAssertEqual(reordered.map(\.id), [claudeTwo.id, codex.id, claudeOne.id])
        XCTAssertEqual(
            reordered.filter { $0.provider == .claude }.map(\.label),
            ["Claude Two", "Claude One"]
        )
    }

    func testMovingProfileNoOpsAtBoundariesAndForUnknownIDs() {
        let first = AccountProfile(provider: .claude, label: "First")
        let second = AccountProfile(provider: .claude, label: "Second")
        let profiles = [first, second]

        XCTAssertEqual(
            AccountProfileOrdering.movingProfile(first.id, up: true, in: profiles).map(\.id),
            profiles.map(\.id)
        )
        XCTAssertEqual(
            AccountProfileOrdering.movingProfile(second.id, up: false, in: profiles).map(\.id),
            profiles.map(\.id)
        )
        XCTAssertEqual(
            AccountProfileOrdering.movingProfile(UUID(), up: true, in: profiles).map(\.id),
            profiles.map(\.id)
        )
    }

    func testProviderLoginCommandsMatchCurrentCLIs() {
        XCTAssertEqual(Provider.claude.loginCommand, "claude auth login")
        XCTAssertEqual(Provider.codex.loginCommand, "codex login")
    }

    func testCodexTerminalLoginClearsTheLocalSessionFirstWhenOneExists() {
        XCTAssertEqual(Provider.codex.terminalLoginCommand(hasExistingSession: false), "codex login")
        XCTAssertEqual(
            Provider.codex.terminalLoginCommand(hasExistingSession: true),
            #"rm -f "${CODEX_HOME:-$HOME/.codex}/auth.json"; codex login"#
        )
    }

    /// `codex logout` revokes the tokens at OpenAI, which would kill the copy
    /// of the previous account the app saved just before the login.
    func testCodexTerminalLoginNeverRevokesTheSavedAccount() {
        for hasExistingSession in [false, true] {
            for exitWhenDone in [false, true] {
                let command = Provider.codex.terminalLoginCommand(
                    hasExistingSession: hasExistingSession,
                    exitWhenDone: exitWhenDone
                )
                XCTAssertFalse(command.contains("logout"), command)
            }
        }
    }

    func testClaudeTerminalLoginIsUnaffectedByExistingSession() {
        XCTAssertEqual(Provider.claude.terminalLoginCommand(hasExistingSession: false), "claude auth login")
        XCTAssertEqual(Provider.claude.terminalLoginCommand(hasExistingSession: true), "claude auth login")
    }

    func testAutoLaunchedLoginCommandsExitCleanly() {
        XCTAssertEqual(
            Provider.claude.terminalLoginCommand(hasExistingSession: false, exitWhenDone: true),
            "claude auth login; exit"
        )
        XCTAssertEqual(
            Provider.codex.terminalLoginCommand(hasExistingSession: true, exitWhenDone: true),
            #"rm -f "${CODEX_HOME:-$HOME/.codex}/auth.json"; codex login; exit"#
        )
        XCTAssertEqual(
            Provider.codex.terminalLoginCommand(hasExistingSession: false),
            "codex login",
            "The clipboard-safe command must not exit an existing shell"
        )
    }

    func testIdentitiesMatchOnAccountID() {
        let left = AccountIdentity(email: "left@example.com", accountID: "acct-1", source: .codexIDToken)
        let right = AccountIdentity(email: "right@example.com", accountID: "acct-1", source: .dashboard)
        XCTAssertTrue(left.matches(right))
    }

    func testIdentitiesMatchOnEmailCaseInsensitively() {
        let left = AccountIdentity(email: "User@Example.com", source: .dashboard)
        let right = AccountIdentity(email: "user@example.com", source: .claudeCodeUsage)
        XCTAssertTrue(left.matches(right))
    }

    func testDifferentAccountIDsDoNotMatchEvenWithSameEmailAbsent() {
        let left = AccountIdentity(displayName: "A", accountID: "acct-1", source: .codexIDToken)
        let right = AccountIdentity(displayName: "A", accountID: "acct-2", source: .codexIDToken)
        XCTAssertFalse(left.matches(right))
    }

    func testSameEmailAndAccountIDDifferentOrganizationsDoNotMatch() {
        let team = AccountIdentity(
            email: "user@example.com",
            organization: "Team",
            organizationID: "org-team",
            accountID: "acct-1",
            source: .claudeCodeUsage
        )
        let individual = AccountIdentity(
            email: "user@example.com",
            organization: "user@example.com's Organization",
            organizationID: "org-individual",
            accountID: "acct-1",
            source: .claudeCodeUsage
        )

        XCTAssertFalse(team.matches(individual))
    }

    func testSameAccountIDDifferentOrganizationNamesDoNotMatchWhenOrganizationIDsAreMissing() {
        let team = AccountIdentity(
            email: "user@example.com",
            organization: "Team",
            accountID: "acct-1",
            source: .claudeCodeUsage
        )
        let individual = AccountIdentity(
            email: "user@example.com",
            organization: "user@example.com's Organization",
            accountID: "acct-1",
            source: .claudeCodeUsage
        )

        XCTAssertFalse(team.matches(individual))
    }

    func testMatchingOrganizationAloneDoesNotMatch() {
        let left = AccountIdentity(email: "a@example.com", organization: "Acme", source: .dashboard)
        let right = AccountIdentity(email: "b@example.com", organization: "Acme", source: .dashboard)
        XCTAssertFalse(left.matches(right))
    }

    func testAccountProfileRoundTripsPlanLabel() throws {
        // Whole-second dates: appEncoder's ISO8601 drops fractional seconds,
        // so Date() would round-trip unequal by microseconds.
        let stamp = Date(timeIntervalSince1970: 1_783_000_000)
        let profile = AccountProfile(
            provider: .claude,
            label: "Personal",
            planLabel: "Max 20x",
            autoUseCodexRateLimitResets: true,
            createdAt: stamp,
            updatedAt: stamp
        )

        let data = try JSONEncoder.appEncoder.encode(profile)
        let decoded = try JSONDecoder.appDecoder.decode(AccountProfile.self, from: data)

        XCTAssertEqual(decoded, profile)
        XCTAssertEqual(decoded.planLabel, "Max 20x")
        XCTAssertTrue(decoded.autoUseCodexRateLimitResets)
    }

    /// Profiles persisted before `planLabel` existed must still decode (with
    /// a nil plan) rather than throwing and wiping profiles.json on launch.
    func testDecodesLegacyProfileWithoutPlanLabelKey() throws {
        let id = UUID()
        let storeID = UUID()
        let json = """
        {
          "id": "\(id.uuidString)",
          "provider": "claude",
          "label": "Personal",
          "webDataStoreKind": "isolated",
          "webDataStoreID": "\(storeID.uuidString)",
          "isActiveCLI": false,
          "createdAt": "2026-07-07T00:00:00Z",
          "updatedAt": "2026-07-07T00:00:00Z"
        }
        """

        let profile = try JSONDecoder.appDecoder.decode(AccountProfile.self, from: Data(json.utf8))

        XCTAssertNil(profile.planLabel)
        XCTAssertEqual(profile.id, id)
        XCTAssertEqual(profile.label, "Personal")
        XCTAssertEqual(profile.webDataStoreID, storeID)
        XCTAssertFalse(profile.autoUseCodexRateLimitResets)
    }

    func testSnapshotRoundTripsCodexResetAvailabilityAndLegacySnapshotDefaultsNil() throws {
        let stamp = Date(timeIntervalSince1970: 1_783_000_000)
        let snapshot = UsageSnapshot(
            accountID: UUID(),
            provider: .codex,
            codexRateLimitResetAvailability: CodexRateLimitResetAvailability(
                availableCount: 2,
                credits: [
                    CodexRateLimitResetCredit(
                        id: "reset-1",
                        resetType: "futureResetType",
                        status: "futureStatus",
                        grantedAt: stamp,
                        expiresAt: stamp.addingTimeInterval(3600),
                        title: "Reset",
                        description: "Ready"
                    )
                ]
            ),
            codexRateLimitReachedType: "rate_limit_reached",
            source: "Codex app server",
            lastRefreshed: stamp
        )

        let data = try JSONEncoder.appEncoder.encode(snapshot)
        let decoded = try JSONDecoder.appDecoder.decode(UsageSnapshot.self, from: data)
        XCTAssertEqual(decoded, snapshot)
        XCTAssertEqual(decoded.codexRateLimitResetAvailability?.credits?.first?.status, "futureStatus")

        let legacyJSON = """
        {
          "accountID": "\(UUID().uuidString)",
          "provider": "codex",
          "windows": [],
          "riskLevel": "unknown",
          "source": "legacy",
          "lastRefreshed": "2026-07-07T00:00:00Z",
          "parseConfidence": "none",
          "message": ""
        }
        """
        let legacy = try JSONDecoder.appDecoder.decode(UsageSnapshot.self, from: Data(legacyJSON.utf8))
        XCTAssertNil(legacy.codexRateLimitResetAvailability)
        XCTAssertNil(legacy.codexRateLimitReachedType)
    }

    func testSnapshotStaleness() {
        let now = Date()
        let fresh = makeSnapshot(lastRefreshed: now.addingTimeInterval(-60))
        let old = makeSnapshot(lastRefreshed: now.addingTimeInterval(-3600))

        XCTAssertFalse(fresh.isStale(asOf: now))
        XCTAssertTrue(old.isStale(asOf: now))
    }

    func testResetHasElapsed() {
        let now = Date()
        let elapsed = makeSnapshot(lastRefreshed: now.addingTimeInterval(-7200), resetDate: now.addingTimeInterval(-60))
        let pending = makeSnapshot(lastRefreshed: now, resetDate: now.addingTimeInterval(3600))
        let unknown = makeSnapshot(lastRefreshed: now, resetDate: nil)

        XCTAssertTrue(elapsed.resetHasElapsed(asOf: now))
        XCTAssertFalse(pending.resetHasElapsed(asOf: now))
        XCTAssertFalse(unknown.resetHasElapsed(asOf: now))
    }

    /// `allWindowsResetElapsed` is stricter than the scalar `resetHasElapsed`:
    /// a short window rolling over while a weekly is still live must NOT read as
    /// "full quota back" — the quirk behind the over-optimistic Codex hint.
    func testAllWindowsResetElapsedRequiresEveryWindow() {
        let now = Date()
        let past = now.addingTimeInterval(-60)
        let future = now.addingTimeInterval(3600)

        let mixed = makeSnapshot(resetDate: past, windows: [
            makeWindow(id: "session", kind: .session, usedPercent: 20, resetDate: past),
            makeWindow(id: "weekly", kind: .weekly, usedPercent: 90, resetDate: future)
        ])
        // The most-constrained scalar reset has passed, but a live weekly remains.
        XCTAssertTrue(mixed.resetHasElapsed(asOf: now))
        XCTAssertFalse(mixed.allWindowsResetElapsed(asOf: now))

        let allElapsed = makeSnapshot(resetDate: past, windows: [
            makeWindow(id: "session", kind: .session, usedPercent: 20, resetDate: past),
            makeWindow(id: "weekly", kind: .weekly, usedPercent: 90, resetDate: past)
        ])
        XCTAssertTrue(allElapsed.allWindowsResetElapsed(asOf: now))
    }

    /// With no windows the method falls back to the snapshot-level reset date,
    /// so legacy scalar-only snapshots keep behaving as before.
    func testAllWindowsResetElapsedFallsBackToScalarWhenNoWindows() {
        let now = Date()
        let elapsed = makeSnapshot(resetDate: now.addingTimeInterval(-60))
        let pending = makeSnapshot(resetDate: now.addingTimeInterval(3600))

        XCTAssertTrue(elapsed.allWindowsResetElapsed(asOf: now))
        XCTAssertFalse(pending.allWindowsResetElapsed(asOf: now))
    }

    func testSnapshotWithWindowsRoundTrips() throws {
        let reset = Date(timeIntervalSince1970: 1_783_388_580)
        let original = UsageSnapshot(
            accountID: UUID(),
            provider: .codex,
            windows: [
                UsageWindow(id: "codex-300", kind: .session, label: "Session (5h)", usedPercent: 23,
                            resetDate: reset, resetDescription: "in 5h", windowMinutes: 300, riskLevel: .healthy),
                UsageWindow(id: "codex-10080", kind: .weekly, label: "Weekly (7d)", usedPercent: 86,
                            resetDate: reset, windowMinutes: 10080, riskLevel: .warning)
            ],
            includedRemaining: 14,
            includedLimit: 100,
            resetDate: reset,
            riskLevel: .warning,
            source: "test",
            lastRefreshed: Date(timeIntervalSince1970: 1_783_000_000),
            parseConfidence: .high,
            message: "m"
        )

        let data = try JSONEncoder.appEncoder.encode(original)
        let decoded = try JSONDecoder.appDecoder.decode(UsageSnapshot.self, from: data)
        XCTAssertEqual(decoded, original)
    }

    func testSnapshotRoundTripsPayAsYouGoSpend() throws {
        let original = UsageSnapshot(
            accountID: UUID(),
            provider: .claude,
            windows: [
                UsageWindow(id: "session", kind: .session, label: "Session (5h)", usedPercent: 12, riskLevel: .healthy)
            ],
            riskLevel: .healthy,
            source: "test",
            lastRefreshed: Date(timeIntervalSince1970: 1_783_000_000),
            parseConfidence: .high,
            message: "m",
            payAsYouGoState: .enabledIdle,
            payAsYouGoSpend: PayAsYouGoSpend(
                monthlyLimit: 5000,
                usedCredits: 1250,
                utilization: 25,
                currency: "USD",
                decimalPlaces: 2
            )
        )

        let data = try JSONEncoder.appEncoder.encode(original)
        let decoded = try JSONDecoder.appDecoder.decode(UsageSnapshot.self, from: data)
        XCTAssertEqual(decoded, original)
        // The wire value is persisted unscaled; scaling is a display concern.
        XCTAssertEqual(decoded.payAsYouGoSpend?.usedCredits, 1250)
        XCTAssertEqual(decoded.payAsYouGoSpend?.decimalPlaces, 2)
    }

    /// Amounts arrive in minor units. 1250 with 2 decimal places is $12.50, not
    /// $1250 — the 100x overstatement shipped through 1.1.5, and it reached
    /// only the users actually paying overage.
    func testPayAsYouGoSpendSummaryTextScalesMinorUnits() {
        let enUS = Locale(identifier: "en_US")
        XCTAssertEqual(
            PayAsYouGoSpend(monthlyLimit: 5000, usedCredits: 1250, currency: "USD", decimalPlaces: 2)
                .summaryText(locale: enUS),
            "$12.50 of $50 usage credits this month"
        )
        XCTAssertEqual(
            PayAsYouGoSpend(usedCredits: 4200, currency: "USD", decimalPlaces: 2).summaryText(locale: enUS),
            "$42 usage credits this month"
        )
        // A response that omits the scale is still minor units: default to 2.
        XCTAssertEqual(
            PayAsYouGoSpend(usedCredits: 1250).summaryText(locale: enUS),
            "$12.50 usage credits this month"
        )
        // A non-USD account must not be relabelled as dollars.
        XCTAssertEqual(
            PayAsYouGoSpend(usedCredits: 14157, currency: "BRL", decimalPlaces: 2).summaryText(locale: enUS),
            "R$141.57 usage credits this month"
        )
        // decimal_places: 0 means the API switched to major units.
        XCTAssertEqual(
            PayAsYouGoSpend(usedCredits: 42, currency: "USD", decimalPlaces: 0).summaryText(locale: enUS),
            "$42 usage credits this month"
        )
        // Utilization is a last-resort fallback; both fraction and percent
        // shapes must read sensibly because the API's shape is unconfirmed.
        XCTAssertEqual(
            PayAsYouGoSpend(utilization: 0.25).summaryText(locale: enUS),
            "Usage credits at 25% of this month's cap"
        )
        XCTAssertEqual(
            PayAsYouGoSpend(utilization: 25).summaryText(locale: enUS),
            "Usage credits at 25% of this month's cap"
        )
        XCTAssertNil(PayAsYouGoSpend().summaryText(locale: enUS))
        XCTAssertNil(PayAsYouGoSpend(monthlyLimit: 5000).summaryText(locale: enUS))
    }

    /// The load-bearing migration guarantee: snapshots persisted before
    /// `windows` existed must still decode (with an empty windows array) rather
    /// than throwing and wiping stored usage on first launch.
    func testDecodesLegacySnapshotWithoutWindowsKey() throws {
        let id = UUID()
        let json = """
        {
          "accountID": "\(id.uuidString)",
          "provider": "claude",
          "includedRemaining": 30,
          "includedLimit": 100,
          "resetDate": "2026-07-10T04:00:00Z",
          "resetDescription": "Jul 10",
          "riskLevel": "healthy",
          "source": "legacy",
          "lastRefreshed": "2026-07-07T00:00:00Z",
          "parseConfidence": "high",
          "message": "legacy"
        }
        """

        let snapshot = try JSONDecoder.appDecoder.decode(UsageSnapshot.self, from: Data(json.utf8))
        XCTAssertTrue(snapshot.windows.isEmpty)
        XCTAssertEqual(snapshot.accountID, id)
        XCTAssertEqual(snapshot.includedRemaining, 30)
        XCTAssertEqual(snapshot.usedFraction, 0.7)
        XCTAssertEqual(snapshot.riskLevel, .healthy)
        // Legacy snapshots still surface a window for display/alerts via the fallback.
        XCTAssertEqual(snapshot.displayWindows.count, 1)
        XCTAssertNil(snapshot.payAsYouGoSpend)
    }

    func testOrderedDisplayWindowsCollapsesDuplicateIDsKeepingLastOccurrence() {
        let snapshot = makeSnapshot(windows: [
            makeWindow(id: "weekly-all", kind: .weekly, usedPercent: 40),
            makeWindow(id: "session", kind: .session, usedPercent: 10),
            makeWindow(id: "weekly-all", kind: .weekly, usedPercent: 86)
        ])

        let ordered = snapshot.orderedDisplayWindows
        XCTAssertEqual(ordered.map(\.id), ["session", "weekly-all"])
        // The later capture wins: the stale 40% reading is dropped.
        XCTAssertEqual(ordered.last?.usedPercent, 86)
    }

    func testOrderedDisplayWindowsSortsSessionWeeklyScopedOther() {
        let snapshot = makeSnapshot(windows: [
            makeWindow(id: "extra", kind: .other),
            makeWindow(id: "weekly-fable", kind: .weeklyScoped),
            makeWindow(id: "weekly-all", kind: .weekly),
            makeWindow(id: "session", kind: .session)
        ])

        XCTAssertEqual(
            snapshot.orderedDisplayWindows.map(\.kind),
            [.session, .weekly, .weeklyScoped, .other]
        )
    }

    func testOrderedDisplayWindowsTieBreaksOnLabelWithinAKind() {
        let snapshot = makeSnapshot(windows: [
            makeWindow(id: "weekly-fable", kind: .weeklyScoped, label: "Week (Fable)"),
            makeWindow(id: "weekly-all", kind: .weeklyScoped, label: "Week (All)")
        ])

        XCTAssertEqual(snapshot.orderedDisplayWindows.map(\.id), ["weekly-all", "weekly-fable"])
    }

    /// Legacy scalar-only snapshots (no windows, just includedRemaining/Limit)
    /// still surface their synthesized fallback window through the ordered API.
    func testOrderedDisplayWindowsSynthesizesWindowForLegacyScalarSnapshot() {
        let snapshot = UsageSnapshot(
            accountID: UUID(),
            provider: .claude,
            includedRemaining: 30,
            includedLimit: 100,
            riskLevel: .healthy,
            source: "legacy",
            parseConfidence: .high
        )

        let ordered = snapshot.orderedDisplayWindows
        XCTAssertEqual(ordered.count, 1)
        XCTAssertEqual(ordered.first?.id, "primary")
        XCTAssertEqual(ordered.first?.kind, .other)
        XCTAssertEqual(ordered.first?.usedPercent ?? 0, 70, accuracy: 0.0001)
    }

    func testOrderedDisplayWindowsEmptyWhenNoWindowsAndNoScalars() {
        XCTAssertTrue(makeSnapshot().orderedDisplayWindows.isEmpty)
    }

    func testWindowOfKindReturnsFirstMatchInDisplayOrder() {
        let snapshot = makeSnapshot(windows: [
            makeWindow(id: "weekly-fable", kind: .weeklyScoped, label: "Week (Fable)", usedPercent: 12),
            makeWindow(id: "session", kind: .session, usedPercent: 40),
            makeWindow(id: "weekly-all", kind: .weeklyScoped, label: "Week (All)", usedPercent: 55)
        ])

        XCTAssertEqual(snapshot.window(ofKind: .session)?.id, "session")
        // Two weeklyScoped windows: the first in display order (label tie-break) wins.
        XCTAssertEqual(snapshot.window(ofKind: .weeklyScoped)?.id, "weekly-all")
        XCTAssertNil(snapshot.window(ofKind: .weekly))
    }

    func testPrimaryWeeklyWindowPrefersWeeklyThenFallsBackToScoped() {
        let both = makeSnapshot(windows: [
            makeWindow(id: "weekly-fable", kind: .weeklyScoped),
            makeWindow(id: "weekly-all", kind: .weekly)
        ])
        XCTAssertEqual(both.primaryWeeklyWindow?.id, "weekly-all")

        let scopedOnly = makeSnapshot(windows: [
            makeWindow(id: "session", kind: .session),
            makeWindow(id: "weekly-fable", kind: .weeklyScoped)
        ])
        XCTAssertEqual(scopedOnly.primaryWeeklyWindow?.id, "weekly-fable")

        XCTAssertNil(makeSnapshot(windows: [makeWindow(id: "session", kind: .session)]).primaryWeeklyWindow)
    }

    /// Window-id slugs are a contract between the TUI parser and the usage
    /// API client: alert dedupe keys must survive flipping between sources,
    /// so the shared slug behavior is pinned here.
    func testUsageWindowIDSlug() {
        XCTAssertEqual(UsageWindowID.slug("Fable"), "fable")
        XCTAssertEqual(UsageWindowID.slug("All Models"), "all-models")
        XCTAssertEqual(UsageWindowID.slug(""), "window")
    }

    func testFlexibleISO8601ParsesWithAndWithoutFractionalSeconds() throws {
        XCTAssertEqual(
            FlexibleISO8601.date(from: "2026-07-13T06:00:00+00:00"),
            Date(timeIntervalSince1970: 1_783_922_400)
        )
        let fractional = try XCTUnwrap(FlexibleISO8601.date(from: "2026-07-08T00:49:59.940321+00:00"))
        XCTAssertEqual(fractional.timeIntervalSince1970, 1_783_471_799.940321, accuracy: 0.01)
        XCTAssertNil(FlexibleISO8601.date(from: "not a date"))
    }

    /// Every surface states a limit as what is left. It is derived from the
    /// rounded used share so "used" and "left" always add up to 100, and it
    /// never goes below 0 or above 100.
    func testUsagePercentLeftComplementsTheRoundedUsedShare() {
        XCTAssertEqual(UsagePercent.left(usedPercent: 85), 15)
        XCTAssertEqual(UsagePercent.left(usedPercent: 72.5), 27)
        XCTAssertEqual(UsagePercent.left(usedPercent: 72.5) + UsagePercent.rounded(72.5), 100)
        XCTAssertEqual(UsagePercent.left(usedPercent: 120), 0)
        XCTAssertEqual(UsagePercent.left(usedPercent: -3), 100)
        XCTAssertEqual(UsagePercent.leftValue(usedPercent: 85), "15%")
        XCTAssertEqual(UsagePercent.leftText(usedPercent: 85), "15% left")
    }

    func testDurationPhraseShortRoundsUpThroughTiers() {
        XCTAssertEqual(DurationPhrase.short(0), "1m")
        XCTAssertEqual(DurationPhrase.short(-30), "1m")
        XCTAssertEqual(DurationPhrase.short(59 * 60), "59m")
        XCTAssertEqual(DurationPhrase.short(59 * 60 + 1), "1h")
        XCTAssertEqual(DurationPhrase.short(3 * 3_600), "3h")
        XCTAssertEqual(DurationPhrase.short(47 * 3_600), "47h")
        XCTAssertEqual(DurationPhrase.short(47 * 3_600 + 1), "2d")
        XCTAssertEqual(DurationPhrase.short(5 * 24 * 3_600), "5d")
    }

    func testUsageResetTimingFormatsFutureDatesAcrossDurationTiers() {
        let now = Date(timeIntervalSince1970: 1_783_000_000)

        XCTAssertEqual(
            UsageResetTiming.compactText(resetDate: now.addingTimeInterval(3 * 60), resetDescription: nil, now: now),
            "Resets in 3m"
        )
        XCTAssertEqual(
            UsageResetTiming.compactText(resetDate: now.addingTimeInterval(3 * 3_600), resetDescription: nil, now: now),
            "Resets in 3h"
        )
        XCTAssertEqual(
            UsageResetTiming.compactText(resetDate: now.addingTimeInterval(3 * 24 * 3_600), resetDescription: nil, now: now),
            "Resets in 3d"
        )
    }

    func testUsageResetTimingMarksElapsedDateAndPrefersItOverProviderText() {
        let now = Date(timeIntervalSince1970: 1_783_000_000)

        XCTAssertEqual(
            UsageResetTiming.compactText(
                resetDate: now.addingTimeInterval(-1),
                resetDescription: "tomorrow",
                now: now
            ),
            "Reset passed"
        )
    }

    func testUsageResetTimingNormalizesProviderTextFallback() {
        XCTAssertEqual(
            UsageResetTiming.compactText(resetDate: nil, resetDescription: " in 5h "),
            "Resets in 5h"
        )
        XCTAssertEqual(
            UsageResetTiming.compactText(resetDate: nil, resetDescription: "resets Tuesday"),
            "Resets Tuesday"
        )
        XCTAssertNil(UsageResetTiming.compactText(resetDate: nil, resetDescription: "  "))
        XCTAssertNil(UsageResetTiming.compactText(resetDate: nil, resetDescription: nil))
    }

    func testUsagePaceTimingMatchesResetDurationTiersAndFadesOnceElapsed() {
        let now = Date(timeIntervalSince1970: 1_783_000_000)

        XCTAssertEqual(
            UsageResetTiming.compactPaceText(depletesAt: now.addingTimeInterval(45 * 60), now: now),
            "empty in 45m"
        )
        XCTAssertEqual(
            UsageResetTiming.compactPaceText(depletesAt: now.addingTimeInterval(2 * 3_600), now: now),
            "empty in 2h"
        )
        // A projection the clock has overtaken drops out rather than sticking
        // at the "1m" floor the duration phrase would otherwise report.
        XCTAssertNil(UsageResetTiming.compactPaceText(depletesAt: now.addingTimeInterval(-60), now: now))
        XCTAssertNil(UsageResetTiming.compactPaceText(depletesAt: now, now: now))
    }

    func testMostConstrainedWindowPicksHighestUsedPercent() {
        let snapshot = makeSnapshot(windows: [
            makeWindow(id: "session", kind: .session, usedPercent: 23),
            makeWindow(id: "weekly-all", kind: .weekly, usedPercent: 86),
            makeWindow(id: "weekly-fable", kind: .weeklyScoped, usedPercent: 51)
        ])

        XCTAssertEqual(snapshot.mostConstrainedWindow?.id, "weekly-all")
        XCTAssertNil(makeSnapshot().mostConstrainedWindow)
    }

    func testPrimaryLimitsExcludeScopedWeekly() {
        let snapshot = makeSnapshot(windows: [
            makeWindow(id: "session", kind: .session, usedPercent: 3, riskLevel: .healthy),
            makeWindow(id: "weekly-all", kind: .weekly, usedPercent: 12, riskLevel: .healthy),
            makeWindow(id: "weekly-fable", kind: .weeklyScoped, usedPercent: 100, riskLevel: .depleted)
        ])

        XCTAssertEqual(snapshot.primaryLimitWindows.map(\.id), ["session", "weekly-all"])
        XCTAssertEqual(snapshot.primaryConstrainedWindow?.id, "weekly-all")
    }

    func testPrimaryWeeklyDoesNotFallBackToScopedWeekly() {
        let snapshot = makeSnapshot(windows: [
            makeWindow(id: "session", kind: .session, usedPercent: 3, riskLevel: .healthy),
            makeWindow(id: "weekly-fable", kind: .weeklyScoped, usedPercent: 22, riskLevel: .warning)
        ])

        XCTAssertEqual(snapshot.primaryLimitWindows.map(\.id), ["session"])
        XCTAssertEqual(snapshot.primaryConstrainedWindow?.id, "session")
    }

    // MARK: - billingUsageMode

    /// An explicit `.enabledActive` from the API overrides the used-fraction
    /// bands: even a low-utilization reading is "over limit, paying" when the
    /// account has exhausted included usage onto credits.
    func testBillingModeEnabledActiveOverridesUsedFractionBands() {
        let snapshot = makeBillingSnapshot(payState: .enabledActive, usedFraction: 0.2)
        XCTAssertEqual(snapshot.billingUsageMode, .overLimitPayAsYouGo)
    }

    /// Overage merely *enabled* as a backstop (`.enabledIdle`) while included
    /// usage is fine must NOT alarm — it reads as a normal included
    /// subscription, not pay-as-you-go. (Regression guard for the false
    /// "Pay as you go" badge on healthy accounts.)
    func testBillingModeEnabledIdleReadsAsIncludedSubscription() {
        XCTAssertEqual(makeBillingSnapshot(payState: .enabledIdle, usedFraction: 0.3).billingUsageMode,
                       .includedSubscription)
        XCTAssertEqual(makeBillingSnapshot(payState: .enabledIdle, usedFraction: 0.9).billingUsageMode,
                       .includedSubscriptionNearLimit)
    }

    /// `.disabled` (overage explicitly off) falls through to the used-fraction
    /// bands exactly as before.
    func testBillingModeDisabledFallsBackToUsedFractionBands() {
        XCTAssertEqual(makeBillingSnapshot(payState: .disabled, usedFraction: 0.9).billingUsageMode,
                       .includedSubscriptionNearLimit)
        XCTAssertEqual(makeBillingSnapshot(payState: .disabled, usedFraction: 0.4).billingUsageMode,
                       .includedSubscription)
    }

    /// A nil state (TUI / dashboard / legacy) keeps the pre-existing string-scan
    /// behavior — nothing regresses for sources that can't report the block.
    func testBillingModeNilStateUsesStringScanFallback() {
        let payg = makeBillingSnapshot(payState: nil, usedFraction: nil,
                                       creditStatus: "You are on pay-as-you-go credits.",
                                       riskLevel: .depleted)
        XCTAssertEqual(payg.billingUsageMode, .overLimitPayAsYouGo)

        let included = makeBillingSnapshot(payState: nil, usedFraction: 0.5)
        XCTAssertEqual(included.billingUsageMode, .includedSubscription)
    }

    func testBillingModeStaleShortCircuitsToNeedsLogin() {
        let snapshot = makeBillingSnapshot(payState: .enabledActive, usedFraction: 0.2, riskLevel: .stale)
        XCTAssertEqual(snapshot.billingUsageMode, .needsLogin)
    }

    private func makeBillingSnapshot(
        payState: PayAsYouGoState?,
        usedFraction: Double?,
        creditStatus: String? = nil,
        riskLevel: RiskLevel = .healthy
    ) -> UsageSnapshot {
        // usedFraction is derived from includedRemaining/includedLimit, so map
        // the requested fraction back onto those scalar fields.
        let includedRemaining = usedFraction.map { (1 - $0) * 100 }
        return UsageSnapshot(
            accountID: UUID(),
            provider: .claude,
            includedRemaining: includedRemaining,
            includedLimit: includedRemaining == nil ? nil : 100,
            creditStatus: creditStatus,
            riskLevel: riskLevel,
            source: "test",
            payAsYouGoState: payState
        )
    }

    private func makeSnapshot(
        lastRefreshed: Date = Date(),
        resetDate: Date? = nil,
        windows: [UsageWindow] = []
    ) -> UsageSnapshot {
        UsageSnapshot(
            accountID: UUID(),
            provider: .claude,
            windows: windows,
            resetDate: resetDate,
            riskLevel: .healthy,
            source: "test",
            lastRefreshed: lastRefreshed,
            parseConfidence: .high
        )
    }

    private func makeWindow(
        id: String,
        kind: UsageWindowKind,
        label: String? = nil,
        usedPercent: Double = 0,
        resetDate: Date? = nil,
        riskLevel: RiskLevel = .unknown
    ) -> UsageWindow {
        UsageWindow(id: id, kind: kind, label: label ?? id, usedPercent: usedPercent, resetDate: resetDate, riskLevel: riskLevel)
    }
}
