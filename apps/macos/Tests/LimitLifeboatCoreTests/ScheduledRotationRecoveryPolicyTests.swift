import Foundation
import XCTest
@testable import LimitLifeboatCore

final class ScheduledRotationRecoveryPolicyTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_783_000_000)
    private let policy = ScheduledRotationRecoveryPolicy()

    /// The eligibility and backoff rules on their own, without the daily limit.
    private func shouldAttempt(
        after error: ClaudeAccountUsageFetchError,
        isActiveCLI: Bool,
        accountIsLiveElsewhere: Bool,
        previous: ScheduledRotationRecoveryPolicy.AttemptRecord?,
        now: Date
    ) -> Bool {
        policy.decision(
            after: error,
            isActiveCLI: isActiveCLI,
            accountIsLiveElsewhere: accountIsLiveElsewhere,
            previous: previous,
            lastIdleRotation: nil,
            dailyLimitApplies: false,
            now: now
        ) == .attempt
    }

    func testFirstDeferralIsEligible() {
        XCTAssertTrue(shouldAttempt(
            after: .interactiveRefreshRequired,
            isActiveCLI: false,
            accountIsLiveElsewhere: false,
            previous: nil,
            now: now
        ))
        XCTAssertTrue(shouldAttempt(
            after: .credentialRepairRequired(
                ClaudeCredentialRepairRequiredError(reason: "pending journal")
            ),
            isActiveCLI: false,
            accountIsLiveElsewhere: false,
            previous: nil,
            now: now
        ))
    }

    func testActiveOrSharedAccountsAreNeverEligible() {
        XCTAssertFalse(shouldAttempt(
            after: .interactiveRefreshRequired,
            isActiveCLI: true,
            accountIsLiveElsewhere: false,
            previous: nil,
            now: now
        ))
        XCTAssertFalse(shouldAttempt(
            after: .interactiveRefreshRequired,
            isActiveCLI: false,
            accountIsLiveElsewhere: true,
            previous: nil,
            now: now
        ))
    }

    func testNonDeferralErrorsAreNeverEligible() {
        let ineligible: [ClaudeAccountUsageFetchError] = [
            .noCredentials,
            .keychainLocked,
            .accountActiveElsewhere,
            .rotationDeferred(ClaudeCredentialRepairRequiredError(reason: "lease busy")),
            .credentialRecoveryFailed(ClaudeCredentialRepairRequiredError(reason: "terminal")),
            .credentialUnavailable(ClaudeCredentialRepairRequiredError(reason: "duplicate")),
            .refreshFailed(ClaudeOAuthError.missingRefreshToken),
            .unauthorized,
            .forbidden,
            .transport(ClaudeUsageAPIError.malformedResponse)
        ]
        for error in ineligible {
            XCTAssertFalse(shouldAttempt(
                after: error,
                isActiveCLI: false,
                accountIsLiveElsewhere: false,
                previous: nil,
                now: now
            ), "Expected \(error) to be ineligible for automatic recovery")
        }
    }

    func testCooloffSpacesConsecutiveAttempts() {
        let previous = ScheduledRotationRecoveryPolicy.AttemptRecord(
            lastAttempt: now,
            consecutiveFailures: 1
        )
        XCTAssertFalse(shouldAttempt(
            after: .interactiveRefreshRequired,
            isActiveCLI: false,
            accountIsLiveElsewhere: false,
            previous: previous,
            now: now.addingTimeInterval(policy.cooloff - 1)
        ))
        XCTAssertTrue(shouldAttempt(
            after: .interactiveRefreshRequired,
            isActiveCLI: false,
            accountIsLiveElsewhere: false,
            previous: previous,
            now: now.addingTimeInterval(policy.cooloff)
        ))
    }

    func testFailureCapWaitsForUserOrFreshSnapshot() {
        let exhausted = ScheduledRotationRecoveryPolicy.AttemptRecord(
            lastAttempt: now,
            consecutiveFailures: policy.maxConsecutiveFailures
        )
        // Cooloff alone never re-arms an exhausted episode; only clearing the
        // record (successful snapshot or explicit user Retry) does.
        XCTAssertFalse(shouldAttempt(
            after: .interactiveRefreshRequired,
            isActiveCLI: false,
            accountIsLiveElsewhere: false,
            previous: exhausted,
            now: now.addingTimeInterval(policy.cooloff * 100)
        ))
        XCTAssertTrue(shouldAttempt(
            after: .interactiveRefreshRequired,
            isActiveCLI: false,
            accountIsLiveElsewhere: false,
            previous: nil,
            now: now.addingTimeInterval(policy.cooloff * 100)
        ))
    }

    // MARK: - Once a day for idle accounts

    private let day: TimeInterval = 24 * 60 * 60

    private func decide(
        _ error: ClaudeAccountUsageFetchError = .interactiveRefreshRequired,
        previous: ScheduledRotationRecoveryPolicy.AttemptRecord? = nil,
        lastIdleRotation: Date?,
        dailyLimitApplies: Bool = true
    ) -> ScheduledRotationRecoveryPolicy.Decision {
        policy.decision(
            after: error,
            isActiveCLI: false,
            accountIsLiveElsewhere: false,
            previous: previous,
            lastIdleRotation: lastIdleRotation,
            dailyLimitApplies: dailyLimitApplies,
            now: now
        )
    }

    func testIdleAccountRenewedTodayWaitsForTomorrow() {
        let renewed = now.addingTimeInterval(-8 * 60 * 60)
        XCTAssertEqual(
            decide(lastIdleRotation: renewed),
            .waitForDailyRotation(until: renewed.addingTimeInterval(day))
        )
    }

    func testIdleAccountIsRenewedOnceADayHasPassed() {
        XCTAssertEqual(decide(lastIdleRotation: now.addingTimeInterval(-day)), .attempt)
        XCTAssertEqual(decide(lastIdleRotation: nil), .attempt)
    }

    func testOpeningTheMenuRenewsWithoutWaitingForTheDailyTurn() {
        XCTAssertEqual(
            decide(lastIdleRotation: now.addingTimeInterval(-60 * 60), dailyLimitApplies: false),
            .attempt
        )
    }

    /// The installed app may hold the same single-use refresh token.
    func testDevelopmentBuildNeverRenewsOnItsOwn() {
        let policy = ScheduledRotationRecoveryPolicy(renewsIdleLogins: false)
        func decide(_ error: ClaudeAccountUsageFetchError, dailyLimitApplies: Bool) -> ScheduledRotationRecoveryPolicy.Decision {
            policy.decision(
                after: error,
                isActiveCLI: false,
                accountIsLiveElsewhere: false,
                previous: nil,
                lastIdleRotation: nil,
                dailyLimitApplies: dailyLimitApplies,
                now: now
            )
        }

        XCTAssertEqual(decide(.interactiveRefreshRequired, dailyLimitApplies: true), .skip)
        // Opening the menu is not asking for it either.
        XCTAssertEqual(decide(.interactiveRefreshRequired, dailyLimitApplies: false), .skip)
        // A repair spends no token.
        XCTAssertEqual(
            decide(.credentialRepairRequired(ClaudeCredentialRepairRequiredError(reason: "journal")), dailyLimitApplies: true),
            .attempt
        )
    }

    func testRepairIsNotHeldToTheDailyLimit() {
        // Finishing a rotation that already happened spends no token.
        XCTAssertEqual(
            decide(
                .credentialRepairRequired(ClaudeCredentialRepairRequiredError(reason: "journal")),
                lastIdleRotation: now.addingTimeInterval(-60 * 60)
            ),
            .attempt
        )
    }

    func testFailureCapOutranksTheDailyWait() {
        // An account that keeps failing needs the user, not a calm countdown.
        let failing = ScheduledRotationRecoveryPolicy.AttemptRecord(
            lastAttempt: now.addingTimeInterval(-2 * 60 * 60),
            consecutiveFailures: policy.maxConsecutiveFailures
        )
        XCTAssertEqual(
            decide(previous: failing, lastIdleRotation: now.addingTimeInterval(-60 * 60)),
            .skip
        )
    }

    func testCooloffStillAppliesOnceTheDailyTurnComes() {
        let recent = ScheduledRotationRecoveryPolicy.AttemptRecord(
            lastAttempt: now.addingTimeInterval(-60),
            consecutiveFailures: 1
        )
        XCTAssertEqual(
            decide(previous: recent, lastIdleRotation: now.addingTimeInterval(-2 * day)),
            .skip
        )
        XCTAssertEqual(
            decide(previous: recent, lastIdleRotation: nil, dailyLimitApplies: false),
            .skip
        )
    }

    func testRenewalDateInTheFutureDoesNotHoldTheAccountBack() {
        // The clock moved back; a stale stamp must not freeze the account.
        XCTAssertEqual(decide(lastIdleRotation: now.addingTimeInterval(2 * 60 * 60)), .attempt)
    }

    func testActiveAccountIsNeverHeldOrRenewed() {
        XCTAssertEqual(
            policy.decision(
                after: .interactiveRefreshRequired,
                isActiveCLI: true,
                accountIsLiveElsewhere: false,
                previous: nil,
                lastIdleRotation: now.addingTimeInterval(-60 * 60),
                dailyLimitApplies: true,
                now: now
            ),
            .skip
        )
    }
}
