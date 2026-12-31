import XCTest
@testable import LimitLifeboatCore

final class MenuBarSummaryTests: XCTestCase {
    func testProjectsBothPrimaryLimitsForActiveAccount() {
        let now = Date(timeIntervalSince1970: 10_000)
        let profile = AccountProfile(provider: .claude, label: "Primary", isActiveCLI: true)
        let snapshot = UsageSnapshotFactory.snapshot(
            accountID: profile.id,
            provider: .claude,
            windows: [
                UsageSnapshotFactory.window(
                    descriptor: UsageWindowDescriptor(id: "session", kind: .session, label: "Session"),
                    usedPercent: 25
                ),
                UsageSnapshotFactory.window(
                    descriptor: UsageWindowDescriptor(id: "weekly", kind: .weekly, label: "Weekly"),
                    usedPercent: 85
                )
            ],
            source: "test",
            lastRefreshed: now,
            message: "test"
        )

        let summary = MenuBarSummaryProjector.project(
            profiles: [profile],
            snapshots: [profile.id: snapshot],
            now: now
        )

        XCTAssertEqual(summary.claudeValue, "S 75% W 15%")
        XCTAssertEqual(summary.codexValue, "–")
        XCTAssertEqual(summary.compactValue, "15%")
        XCTAssertEqual(
            summary.activeProviderLimits,
            [
                MenuBarProviderLimits(
                    provider: .claude,
                    limits: [
                        MenuBarLimitValue(label: "S", usedPercent: 25, riskLevel: .healthy),
                        MenuBarLimitValue(label: "W", usedPercent: 85, riskLevel: .warning)
                    ]
                )
            ]
        )
        XCTAssertEqual(summary.riskLevel, .warning)
        XCTAssertTrue(summary.accessibilityText.contains("Primary"))
        XCTAssertTrue(summary.accessibilityText.contains("Session 75 percent left"))
        XCTAssertTrue(summary.accessibilityText.contains("Weekly 15 percent left"))
    }

    func testScopedWeeklyStaysOutOfProviderValueButDrivesCompactStatus() {
        let now = Date(timeIntervalSince1970: 10_000)
        let profile = AccountProfile(provider: .claude, label: "Primary", isActiveCLI: true)
        let snapshot = UsageSnapshotFactory.snapshot(
            accountID: profile.id,
            provider: .claude,
            windows: [
                UsageSnapshotFactory.window(
                    descriptor: UsageWindowDescriptor(id: "session", kind: .session, label: "Session"),
                    usedPercent: 25
                ),
                UsageSnapshotFactory.window(
                    descriptor: UsageWindowDescriptor(id: "weekly-fable", kind: .weeklyScoped, label: "Weekly (Fable)"),
                    usedPercent: 100
                )
            ],
            source: "test",
            lastRefreshed: now,
            message: "test"
        )

        let summary = MenuBarSummaryProjector.project(
            profiles: [profile],
            snapshots: [profile.id: snapshot],
            now: now
        )

        XCTAssertEqual(summary.claudeValue, "S 75% W –")
        XCTAssertEqual(summary.compactValue, "0%")
        XCTAssertEqual(summary.riskLevel, .depleted)
        // The scoped weekly window collapses to its single-letter tag in the
        // menu bar while accessibility keeps the full "Weekly (Fable)" label.
        XCTAssertEqual(summary.activeProviderLimits[0].limits.map(\.label), ["S", "F"])
        XCTAssertTrue(summary.accessibilityText.contains("Fable"))
        XCTAssertTrue(summary.accessibilityText.contains("0 percent left"))
    }

    func testPayAsYouGoAppendsWithoutReplacingPrimaryLimits() {
        let now = Date(timeIntervalSince1970: 10_000)
        let profile = AccountProfile(provider: .claude, label: "Primary", isActiveCLI: true)
        let snapshot = UsageSnapshotFactory.snapshot(
            accountID: profile.id,
            provider: .claude,
            windows: [
                UsageSnapshotFactory.window(
                    descriptor: UsageWindowDescriptor(id: "session", kind: .session, label: "Session"),
                    usedPercent: 100
                ),
                UsageSnapshotFactory.window(
                    descriptor: UsageWindowDescriptor(id: "weekly", kind: .weekly, label: "Weekly"),
                    usedPercent: 82
                )
            ],
            source: "test",
            lastRefreshed: now,
            message: "test",
            payAsYouGoState: .enabledActive
        )

        let summary = MenuBarSummaryProjector.project(
            profiles: [profile],
            snapshots: [profile.id: snapshot],
            now: now
        )

        XCTAssertEqual(summary.claudeValue, "S 0% W 18% PAYG")
        XCTAssertEqual(summary.compactValue, "0%")
        XCTAssertEqual(summary.riskLevel, .depleted)
        XCTAssertTrue(summary.accessibilityText.contains("pay as you go"))
    }

    func testCompactValuePrefersPrimaryWeeklyOverExhaustedScopedLimit() {
        let now = Date(timeIntervalSince1970: 10_000)
        let profile = AccountProfile(provider: .claude, label: "Primary", isActiveCLI: true)
        let snapshot = UsageSnapshotFactory.snapshot(
            accountID: profile.id,
            provider: .claude,
            windows: [
                UsageSnapshotFactory.window(
                    descriptor: UsageWindowDescriptor(id: "session", kind: .session, label: "Session"),
                    usedPercent: 48
                ),
                UsageSnapshotFactory.window(
                    descriptor: UsageWindowDescriptor(id: "weekly-all", kind: .weekly, label: "Weekly (all models)"),
                    usedPercent: 94
                ),
                UsageSnapshotFactory.window(
                    descriptor: UsageWindowDescriptor(id: "weekly-fable", kind: .weeklyScoped, label: "Weekly (Fable)"),
                    usedPercent: 100
                )
            ],
            source: "test",
            lastRefreshed: now,
            message: "test"
        )

        let summary = MenuBarSummaryProjector.project(
            profiles: [profile],
            snapshots: [profile.id: snapshot],
            now: now
        )

        XCTAssertEqual(summary.compactValue, "6%")
        XCTAssertEqual(summary.riskLevel, .warning)
        XCTAssertTrue(summary.accessibilityText.contains("Weekly (Fable) 0 percent left"))
    }

    func testCompactValueKeepsSessionWhileWeeklyIsHealthy() {
        let now = Date(timeIntervalSince1970: 10_000)
        let profile = AccountProfile(provider: .claude, label: "Primary", isActiveCLI: true)
        let snapshot = UsageSnapshotFactory.snapshot(
            accountID: profile.id,
            provider: .claude,
            windows: [
                UsageSnapshotFactory.window(
                    descriptor: UsageWindowDescriptor(id: "session", kind: .session, label: "Session"),
                    usedPercent: 30
                ),
                UsageSnapshotFactory.window(
                    descriptor: UsageWindowDescriptor(id: "weekly", kind: .weekly, label: "Weekly"),
                    usedPercent: 70
                )
            ],
            source: "test",
            lastRefreshed: now,
            message: "test"
        )

        let summary = MenuBarSummaryProjector.project(
            profiles: [profile],
            snapshots: [profile.id: snapshot],
            now: now
        )

        XCTAssertEqual(summary.compactValue, "70%")
        XCTAssertEqual(summary.riskLevel, .healthy)
    }

    func testMissingSnapshotAndMissingActiveAccountHaveDistinctValues() {
        let profile = AccountProfile(provider: .claude, label: "Primary", isActiveCLI: true)

        let missingSnapshot = MenuBarSummaryProjector.project(
            profiles: [profile],
            snapshots: [:]
        )
        let noActive = MenuBarSummaryProjector.project(
            profiles: [AccountProfile(provider: .claude, label: "Inactive")],
            snapshots: [:]
        )

        XCTAssertEqual(missingSnapshot.claudeValue, "S ? W ?")
        XCTAssertEqual(noActive.claudeValue, "–")
        XCTAssertEqual(
            missingSnapshot.activeProviderLimits,
            [MenuBarProviderLimits(provider: .claude, limits: [])]
        )
        XCTAssertTrue(noActive.activeProviderLimits.isEmpty)
    }

    func testStaleHealthyReadingNeverAppearsInMenuOrTooltip() {
        let now = Date(timeIntervalSince1970: 10_000)
        let profile = AccountProfile(provider: .codex, label: "Codex", isActiveCLI: true)
        let snapshot = UsageSnapshotFactory.snapshot(
            accountID: profile.id,
            provider: .codex,
            windows: [
                UsageSnapshotFactory.window(
                    descriptor: UsageWindowDescriptor(id: "session", kind: .session, label: "Session"),
                    usedPercent: 20
                )
            ],
            source: "test",
            lastRefreshed: now.addingTimeInterval(-UsageThresholds.standard.staleAfter - 1),
            message: "test"
        )

        let summary = MenuBarSummaryProjector.project(
            profiles: [profile],
            snapshots: [profile.id: snapshot],
            now: now
        )

        XCTAssertEqual(summary.codexValue, "S ? W ?")
        XCTAssertEqual(summary.riskLevel, .stale)
        XCTAssertEqual(summary.compactValue, "?")
        XCTAssertFalse(summary.accessibilityText.contains("80 percent"))
        XCTAssertTrue(summary.activeProviderLimits[0].limits.isEmpty)
    }

    func testCompactValueChoosesTightestWindowAcrossActiveProviders() {
        let now = Date(timeIntervalSince1970: 10_000)
        let claude = AccountProfile(provider: .claude, label: "Claude", isActiveCLI: true)
        let codex = AccountProfile(provider: .codex, label: "Codex", isActiveCLI: true)
        let claudeSnapshot = UsageSnapshotFactory.snapshot(
            accountID: claude.id,
            provider: .claude,
            windows: [
                UsageSnapshotFactory.window(
                    descriptor: UsageWindowDescriptor(id: "weekly-model", kind: .weeklyScoped, label: "Model"),
                    usedPercent: 72
                )
            ],
            source: "test",
            lastRefreshed: now,
            message: "test"
        )
        let codexSnapshot = UsageSnapshotFactory.snapshot(
            accountID: codex.id,
            provider: .codex,
            windows: [
                UsageSnapshotFactory.window(
                    descriptor: UsageWindowDescriptor(id: "session", kind: .session, label: "Session"),
                    usedPercent: 91
                )
            ],
            source: "test",
            lastRefreshed: now,
            message: "test"
        )

        let summary = MenuBarSummaryProjector.project(
            profiles: [claude, codex],
            snapshots: [claude.id: claudeSnapshot, codex.id: codexSnapshot],
            now: now
        )

        XCTAssertEqual(summary.compactValue, "9%")
        XCTAssertEqual(summary.riskLevel, .warning)
        XCTAssertEqual(summary.activeProviderLimits.map(\.provider), [.claude, .codex])
        XCTAssertEqual(summary.activeProviderLimits[0].limits.map(\.usedPercent), [72])
        XCTAssertEqual(summary.activeProviderLimits[1].limits.map(\.usedPercent), [91])
    }

    func testCompactValueDistinguishesUnavailableFromNoActiveAccount() {
        let active = AccountProfile(provider: .claude, label: "Active", isActiveCLI: true)
        let unavailable = MenuBarSummaryProjector.project(profiles: [active], snapshots: [:])
        XCTAssertEqual(unavailable.compactValue, "?")
        XCTAssertEqual(unavailable.riskLevel, .unknown)
        XCTAssertEqual(
            MenuBarSummaryProjector.project(profiles: [], snapshots: [:]).compactValue,
            "–"
        )
    }

    func testEqualCompactValuesUseProviderOrderDeterministically() {
        let now = Date(timeIntervalSince1970: 10_000)
        let claude = AccountProfile(provider: .claude, label: "Claude", isActiveCLI: true)
        let codex = AccountProfile(provider: .codex, label: "Codex", isActiveCLI: true)
        let descriptor = UsageWindowDescriptor(id: "session", kind: .session, label: "Session")
        let claudeSnapshot = UsageSnapshotFactory.snapshot(
            accountID: claude.id,
            provider: .claude,
            windows: [UsageSnapshotFactory.window(descriptor: descriptor, usedPercent: 80)],
            source: "test",
            lastRefreshed: now,
            message: "test"
        )
        let codexSnapshot = UsageSnapshotFactory.snapshot(
            accountID: codex.id,
            provider: .codex,
            windows: [UsageSnapshotFactory.window(descriptor: descriptor, usedPercent: 80)],
            source: "test",
            lastRefreshed: now.addingTimeInterval(-UsageThresholds.standard.staleAfter - 1),
            message: "test"
        )

        let summary = MenuBarSummaryProjector.project(
            profiles: [codex, claude],
            snapshots: [claude.id: claudeSnapshot, codex.id: codexSnapshot],
            now: now
        )

        XCTAssertEqual(summary.compactValue, "20%")
        XCTAssertEqual(summary.riskLevel, .warning)
    }
}
