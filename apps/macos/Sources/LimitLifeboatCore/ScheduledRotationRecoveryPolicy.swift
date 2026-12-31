import Foundation

/// Decides whether a scheduled cycle may automatically run the Retry workflow
/// for a Claude account whose read-only fetch was deferred. Automatic recovery
/// is limited to inactive accounts whose refresh chain no other holder relies
/// on; the shared refresh lease prevents races with the live login. Pure so
/// the eligibility and backoff rules are unit-testable; AppState owns the
/// per-profile ledger and the actual recovery flight.
public struct ScheduledRotationRecoveryPolicy: Sendable {
    /// Outcome of the most recent automatic attempt for one profile. Callers
    /// clear the record on any successful snapshot or explicit user action,
    /// which re-arms the next expiry episode.
    public struct AttemptRecord: Equatable, Sendable {
        public var lastAttempt: Date
        public var consecutiveFailures: Int

        public init(lastAttempt: Date, consecutiveFailures: Int) {
            self.lastAttempt = lastAttempt
            self.consecutiveFailures = consecutiveFailures
        }
    }

    /// Minimum spacing between automatic attempts for one profile. Keeps a
    /// flaky account from spending a token exchange every poll cycle.
    public var cooloff: TimeInterval
    /// After this many consecutive failures the account waits for the user
    /// (Retry) or a fresh snapshot before automating again.
    public var maxConsecutiveFailures: Int

    /// Unattended work renews an idle login at most this often. Every
    /// exchange spends a single-use refresh token, and a lost answer is how a
    /// saved login dies, so an account nobody is using is renewed once a day
    /// rather than each time its access token lapses (about every 8 hours).
    public var minimumIdleRotationInterval: TimeInterval

    /// False when another app may hold the same logins, as in a development
    /// build. Only what the user asks for then spends a refresh token.
    public var renewsIdleLogins: Bool

    /// What a scheduled cycle should do with one deferred account.
    public enum Decision: Equatable, Sendable {
        /// Queue the Retry workflow now.
        case attempt
        /// The account was renewed less than a day ago. Keep its last reading
        /// until `until`, or until the user asks for fresh numbers.
        case waitForDailyRotation(until: Date)
        /// Not something automatic recovery heals, or it is backing off.
        case skip
    }

    public init(
        cooloff: TimeInterval = 30 * 60,
        maxConsecutiveFailures: Int = 3,
        minimumIdleRotationInterval: TimeInterval = 24 * 60 * 60,
        renewsIdleLogins: Bool = true
    ) {
        self.cooloff = cooloff
        self.maxConsecutiveFailures = maxConsecutiveFailures
        self.minimumIdleRotationInterval = minimumIdleRotationInterval
        self.renewsIdleLogins = renewsIdleLogins
    }

    /// Eligible errors are exactly the two deferrals the manual Retry path
    /// heals: an expired token whose rotation was declined by the read-only
    /// intent, and a pending recovery-journal repair. Terminal login failures,
    /// keychain problems, and transport errors stay with the user — retrying
    /// them automatically either cannot succeed or would spend tokens blindly.
    ///
    /// - Parameters:
    ///   - lastIdleRotation: when automatic recovery last renewed this
    ///     account, if known.
    ///   - dailyLimitApplies: false when someone is waiting for the numbers
    ///     (the menu was opened) or automatic switching needs every target
    ///     ready, so only the cool-off and failure cap apply.
    public func decision(
        after error: ClaudeAccountUsageFetchError,
        isActiveCLI: Bool,
        accountIsLiveElsewhere: Bool,
        previous: AttemptRecord?,
        lastIdleRotation: Date?,
        dailyLimitApplies: Bool,
        now: Date
    ) -> Decision {
        guard !isActiveCLI, !accountIsLiveElsewhere else { return .skip }
        let spendsRefreshToken: Bool
        switch error {
        case .interactiveRefreshRequired:
            spendsRefreshToken = true
        case .credentialRepairRequired:
            // A repair finishes a rotation that already happened; it never
            // spends another token, so the daily limit has nothing to save.
            spendsRefreshToken = false
        default:
            return .skip
        }
        if spendsRefreshToken, !renewsIdleLogins { return .skip }
        if let previous, previous.consecutiveFailures >= maxConsecutiveFailures {
            return .skip
        }
        if spendsRefreshToken, dailyLimitApplies, let lastIdleRotation,
           now >= lastIdleRotation {
            let resumes = lastIdleRotation.addingTimeInterval(minimumIdleRotationInterval)
            if now < resumes {
                return .waitForDailyRotation(until: resumes)
            }
        }
        if let previous, now.timeIntervalSince(previous.lastAttempt) < cooloff {
            return .skip
        }
        return .attempt
    }
}
