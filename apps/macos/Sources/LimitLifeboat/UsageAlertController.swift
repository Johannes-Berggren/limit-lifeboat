import AppKit
import Foundation
import LimitLifeboatCore
import UserNotifications

/// Category/action identifiers for the actionable "switch" notifications.
/// Action titles are fixed at registration (dynamic per-target titles would
/// require re-registering the category set before every post, which relabels
/// already-delivered notifications), so the target lives in `userInfo` and
/// the click re-resolves against live advice. File-scope (not nested in the
/// controller) so the nonisolated notification-delegate callbacks can read it.
enum NotificationSwitchAction {
    static let categoryBest = "limit-switch"
    static let categoryThisAccount = "limit-switch-here"
    static let categoryRefresh = "limit-refresh"
    static let categoryBudget = "limit-budget-mode"
    static let categoryPark = "limit-park-sessions"
    static let categoryParkOrSwitch = "limit-park-or-switch"
    static let categoryRenew = "limit-renew"
    static let parkActionID = "park-sessions"
    static let parkActionValue = "park"
    static let budgetActionID = "use-budget-mode"
    static let budgetActionValue = "budget"
    static let budgetModeKey = "budgetMode"
    static let actionID = "switch-now"
    static let refreshActionID = "refresh-now"
    static let actionKey = "action"
    static let actionValue = "switch"
    static let refreshActionValue = "refresh"
    static let renewActionID = "renew-login"
    static let renewActionValue = "renew"
    static let providerKey = "provider"
    static let targetKey = "target"
}

@MainActor
final class UsageAlertController {
    private var lastNotifiedRisk: [AlertWindowKey: RiskLevel] = [:]
    /// Only used for `currentRisk` re-arming, which is session-flag-independent;
    /// alert planning constructs a planner per call with the user's setting.
    private let thresholdPlanner = ThresholdAlertPlanner()
    private let notifiedResetsKey = "notifiedResetDates"
    private let notifiedPaceKey = "notifiedPaceAlerts"
    private let notifiedShortfallKey = "notifiedQuotaShortfalls"
    private let weeklyDigestSentKey = "lastWeeklyDigestSentAt"

    /// Dedupe state for the weekly digest, persisted alongside the other
    /// notified-at records (user *preferences* live in SettingsStore).
    var lastWeeklyDigestSentAt: Date? {
        let value = UserDefaults.standard.double(forKey: weeklyDigestSentKey)
        return value > 0 ? Date(timeIntervalSince1970: value) : nil
    }

    func markWeeklyDigestSent(at date: Date) {
        UserDefaults.standard.set(date.timeIntervalSince1970, forKey: weeklyDigestSentKey)
    }

    func handleWeeklyDigest(_ digest: WeeklyDigest) {
        postNotification(
            identifier: "weekly-digest-\(Int(digest.periodEnd.timeIntervalSince1970))",
            title: digest.title,
            body: digest.body
        )
    }

    private let budgetSuggestionSentKey = "lastBudgetSuggestionSentAt"

    func canSuggestBudgetMode(now: Date) -> Bool {
        let last = UserDefaults.standard.double(forKey: budgetSuggestionSentKey)
        return last == 0 || now.timeIntervalSince1970 - last >= 24 * 3600
    }

    /// Pace alert with nowhere to switch: offer the next cheaper budget mode.
    func handleBudgetSuggestion(_ mode: BudgetMode, profileLabel: String) {
        UserDefaults.standard.set(Date().timeIntervalSince1970, forKey: budgetSuggestionSentKey)
        postNotification(
            identifier: "budget-suggestion-\(mode.rawValue)",
            title: "\(profileLabel): no account left to switch to",
            body: "You're on pace to run out before the reset and no saved account has room. \(mode.displayName) mode stretches what's left: \(mode.summary) It applies to new sessions.",
            categoryIdentifier: NotificationSwitchAction.categoryBudget,
            userInfo: [
                NotificationSwitchAction.actionKey: NotificationSwitchAction.budgetActionValue,
                NotificationSwitchAction.budgetModeKey: mode.rawValue
            ]
        )
    }

    /// A limit runs dry well before it resets while sessions are working.
    /// With a parking suggestion the notification offers it; with another
    /// account to move to, switching comes first.
    /// Once per stage per window life: a heads-up, then at most one warning.
    /// Stored as "<profile>|<window>" → [reset epoch, stage]; a reset date
    /// that moved by more than half an hour is a new life (TUI-sourced reset
    /// dates jitter by minutes).
    func handleShortfallIfNew(_ shortfall: QuotaShortfall, profileLabel: String, hasSwitchCandidate: Bool) {
        let key = "\(shortfall.profileID.uuidString)|\(shortfall.windowID)"
        let stored = UserDefaults.standard.dictionary(forKey: notifiedShortfallKey) as? [String: [Double]] ?? [:]
        if let previous = stored[key], previous.count == 2,
           abs(previous[0] - shortfall.resetAt.timeIntervalSince1970) < 1_800,
           Int(previous[1]) >= shortfall.stage.rawValue {
            return
        }
        markShortfallNotified(shortfall)
        handleShortfall(shortfall, profileLabel: profileLabel, hasSwitchCandidate: hasSwitchCandidate)
    }

    func markShortfallNotified(_ shortfall: QuotaShortfall) {
        var stored = UserDefaults.standard.dictionary(forKey: notifiedShortfallKey) as? [String: [Double]] ?? [:]
        stored["\(shortfall.profileID.uuidString)|\(shortfall.windowID)"] = [
            shortfall.resetAt.timeIntervalSince1970,
            Double(shortfall.stage.rawValue)
        ]
        UserDefaults.standard.set(stored, forKey: notifiedShortfallKey)
    }

    /// Records a pace alert as delivered without posting it, for when the
    /// shortfall alert already covers the same window.
    func suppressPaceAlert(_ alert: PaceAlert) {
        markWindowNotified(
            defaultsKey: notifiedPaceKey,
            profileID: alert.profileID,
            windowID: alert.windowID,
            date: alert.resetDate ?? Date()
        )
    }

    private func handleShortfall(_ shortfall: QuotaShortfall, profileLabel: String, hasSwitchCandidate: Bool) {
        let now = Date()
        var body = QuotaShortfallText.headline(shortfall, now: now) + " " + QuotaShortfallText.detail(shortfall)
        let category: String?
        var userInfo: [String: Any] = [NotificationSwitchAction.providerKey: shortfall.provider.rawValue]
        switch (shortfall.suggestion != nil, hasSwitchCandidate) {
        case (true, true):
            category = NotificationSwitchAction.categoryParkOrSwitch
            userInfo[NotificationSwitchAction.actionKey] = NotificationSwitchAction.parkActionValue
        case (true, false):
            category = NotificationSwitchAction.categoryPark
            userInfo[NotificationSwitchAction.actionKey] = NotificationSwitchAction.parkActionValue
        case (false, true):
            category = NotificationSwitchAction.categoryBest
            userInfo = switchUserInfo(provider: shortfall.provider, targetID: nil)
        case (false, false):
            category = nil
            if shortfall.provider == .claude {
                body += " Star the sessions that matter in the menu so they keep going."
            }
        }
        postNotification(
            identifier: "shortfall-\(shortfall.profileID.uuidString)-\(shortfall.windowID)",
            title: shortfall.stage == .warning
                ? "\(profileLabel): \(shortfall.windowLabel) almost empty"
                : "\(profileLabel): \(shortfall.windowLabel) won't last until the reset",
            body: body,
            categoryIdentifier: category,
            userInfo: userInfo
        )
    }

    func handleShortfallAutoParked(_ shortfall: QuotaShortfall, count: Int) {
        postNotification(
            identifier: "shortfall-parked-\(shortfall.profileID.uuidString)-\(shortfall.windowID)",
            title: count == 1 ? "Parked 1 session to save quota" : "Parked \(count) sessions to save quota",
            body: QuotaShortfallText.headline(shortfall, now: Date())
                + " Starred sessions keep going; parked ones resume when the limit resets, or from the menu."
        )
    }

    func handleColdCacheRisk(_ candidates: [ColdCacheAlertPolicy.Candidate]) {
        let policy = ColdCacheAlertPolicy()
        postNotification(
            identifier: "cold-cache-\(candidates.map { String($0.pid) }.joined(separator: "-"))",
            title: candidates.count == 1 ? "Idle session is about to cost extra" : "Idle sessions are about to cost extra",
            body: policy.notificationBody(for: candidates)
        )
    }

    func handleMemoryGuard(_ assessment: MemoryGuardAssessment) {
        let planner = MemoryGuardAlertPlanner()
        let now = Date()
        // One identifier for every level, so an escalation to critical
        // replaces the earlier warning in Notification Center.
        postNotification(
            identifier: "memory-guard",
            title: planner.title(for: assessment),
            body: planner.body(for: assessment, now: now)
        )
    }

    /// Reset alerts survive relaunches (persisted, keyed by account+window and
    /// reset date) so a restart does not re-announce quotas that were already
    /// reported back. The UserDefaults key is `"<profileID>|<windowID>"`.
    func notifiedResetKeys() -> [AlertWindowKey: Date] {
        windowKeyedDates(forKey: notifiedResetsKey)
    }

    /// Same persistence scheme for "on pace to run out" alerts.
    func notifiedPaceKeys() -> [AlertWindowKey: Date] {
        windowKeyedDates(forKey: notifiedPaceKey)
    }

    private func windowKeyedDates(forKey defaultsKey: String) -> [AlertWindowKey: Date] {
        let stored = UserDefaults.standard.dictionary(forKey: defaultsKey) as? [String: Double] ?? [:]
        var result: [AlertWindowKey: Date] = [:]
        for (key, value) in stored {
            // Legacy entries were bare UUIDs (no window component); drop them —
            // the worst case is one duplicate "quota back" alert after upgrade.
            guard let separator = key.firstIndex(of: "|") else {
                continue
            }
            let idPart = String(key[..<separator])
            let windowID = String(key[key.index(after: separator)...])
            guard let id = UUID(uuidString: idPart), !windowID.isEmpty else {
                continue
            }
            result[AlertWindowKey(profileID: id, windowID: windowID)] = Date(timeIntervalSince1970: value)
        }
        return result
    }

    func handlePaceAlert(_ alert: PaceAlert, provider: Provider, advisedTargetID: UUID? = nil) {
        markWindowNotified(
            defaultsKey: notifiedPaceKey,
            profileID: alert.profileID,
            windowID: alert.windowID,
            date: alert.resetDate ?? Date()
        )

        var parts = [
            "At the current pace, \(provider.displayName) \(alert.windowLabel) usage runs out around \(AbsoluteTimestamp.text(alert.projectedDepletion))."
        ]
        if let reset = alert.resetDate {
            parts.append("The window resets \(AbsoluteTimestamp.text(reset)).")
        }
        postNotification(
            identifier: "pace-\(alert.profileID.uuidString)-\(alert.windowID)-\(Int(alert.projectedDepletion.timeIntervalSince1970))",
            title: "\(alert.profileLabel): on pace to hit the \(alert.windowLabel) limit",
            body: parts.joined(separator: " "),
            categoryIdentifier: NotificationSwitchAction.categoryBest,
            userInfo: switchUserInfo(provider: provider, targetID: advisedTargetID)
        )
    }

    /// Nudges the user when the active account's usage tracking has been paused
    /// too long (its access token expired while the CLI was idle, so background
    /// refresh declined to rotate the live login). The "Refresh Now" action
    /// runs the same user-initiated retry the row's Retry button does.
    func handleUsagePausedStuck(profile: AccountProfile) {
        postNotification(
            identifier: "usage-paused-\(profile.id.uuidString)",
            title: "\(profile.label): usage tracking paused",
            body: "Limit Lifeboat paused refreshing \(profile.provider.displayName) usage so it won't disturb your active login. Tap Refresh Now to update it.",
            categoryIdentifier: NotificationSwitchAction.categoryRefresh,
            userInfo: refreshUserInfo(provider: profile.provider, targetID: profile.id)
        )
    }

    /// A saved, inactive login can no longer be renewed: the provider refused
    /// it, or it passed its expiry. Said once per lost login, so it can be
    /// renewed before the account is needed.
    func handleSavedLoginLost(profile: AccountProfile, loss: ClaudeLoginLoss) {
        let provider = profile.provider.displayName
        let title: String
        let cause: String
        switch loss {
        case .refused:
            title = "\(profile.label): saved login stopped working"
            cause = "\(provider) no longer accepts this account's saved login"
        case .expired:
            title = "\(profile.label): saved login expired"
            cause = "This account's saved \(provider) login has passed its expiry date"
        }
        postNotification(
            identifier: "saved-login-lost-\(profile.id.uuidString)",
            title: title,
            body: "\(cause), so Limit Lifeboat can't switch to it. Choose Renew to sign in again; your active account stays active.",
            categoryIdentifier: NotificationSwitchAction.categoryRenew,
            userInfo: [
                NotificationSwitchAction.actionKey: NotificationSwitchAction.renewActionValue,
                NotificationSwitchAction.providerKey: profile.provider.rawValue,
                NotificationSwitchAction.targetKey: profile.id.uuidString
            ]
        )
    }

    func handleAutoSwitch(fromLabel: String?, toLabel: String, provider: Provider, reason: String?) {
        var parts: [String] = []
        if let fromLabel {
            parts.append("\(fromLabel) was at or near its limit.")
        }
        if let reason {
            parts.append(reason)
        }
        parts.append("New terminal sessions use \(toLabel).")
        postNotification(
            identifier: "autoswitch-\(toLabel)-\(Int(Date().timeIntervalSince1970))",
            title: "Switched \(provider.displayName) CLI to \(toLabel)",
            body: parts.joined(separator: " ")
        )
    }

    func handleAutomaticCodexReset(profileLabel: String, remainingCount: Int?) {
        let remaining = remainingCount.map {
            "\($0) earned \($0 == 1 ? "reset" : "resets") remain."
        } ?? "Refresh Limit Lifeboat to confirm the remaining reset count."
        postNotification(
            identifier: "codex-auto-reset-\(Int(Date().timeIntervalSince1970))",
            title: "Used an earned Codex reset for \(profileLabel)",
            body: "The eligible Codex limit windows were reset before switching accounts. \(remaining)"
        )
    }

    /// Drops every persisted and in-memory dedupe key for a removed profile
    /// so UserDefaults does not accumulate dead entries forever.
    func forgetProfile(_ profileID: UUID) {
        let prefix = "\(profileID.uuidString)|"
        for defaultsKey in [notifiedResetsKey, notifiedPaceKey, notifiedShortfallKey] {
            let stored = UserDefaults.standard.dictionary(forKey: defaultsKey) ?? [:]
            let remaining = stored.filter { !$0.key.hasPrefix(prefix) }
            UserDefaults.standard.set(remaining, forKey: defaultsKey)
        }
        lastNotifiedRisk = lastNotifiedRisk.filter { $0.key.profileID != profileID }
    }

    // MARK: - Shared posting/persistence

    private func markWindowNotified(defaultsKey: String, profileID: UUID, windowID: String, date: Date) {
        var stored = UserDefaults.standard.dictionary(forKey: defaultsKey) as? [String: Double] ?? [:]
        stored["\(profileID.uuidString)|\(windowID)"] = date.timeIntervalSince1970
        UserDefaults.standard.set(stored, forKey: defaultsKey)
    }

    private func postNotification(
        identifier: String,
        title: String,
        body: String,
        categoryIdentifier: String? = nil,
        userInfo: [String: Any]? = nil
    ) {
        // UNUserNotificationCenter requires a real bundle; an unbundled
        // `swift run` must not crash.
        guard Bundle.main.bundleIdentifier != nil else {
            return
        }
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = body
        content.sound = .default
        if let categoryIdentifier {
            content.categoryIdentifier = categoryIdentifier
        }
        if let userInfo {
            content.userInfo = userInfo
        }
        let request = UNNotificationRequest(identifier: identifier, content: content, trigger: nil)
        UNUserNotificationCenter.current().add(request) { error in
            guard let error else { return }
            AppLog.notifications.error("macOS refused a notification: \(error.localizedDescription, privacy: .public)")
        }
        NSApplication.shared.requestUserAttention(.informationalRequest)
    }

    /// The switch-action payload. The posted-time target is a fallback only;
    /// the click handler re-resolves against live advice.
    private func switchUserInfo(provider: Provider, targetID: UUID?) -> [String: Any] {
        var info: [String: Any] = [
            NotificationSwitchAction.actionKey: NotificationSwitchAction.actionValue,
            NotificationSwitchAction.providerKey: provider.rawValue
        ]
        if let targetID {
            info[NotificationSwitchAction.targetKey] = targetID.uuidString
        }
        return info
    }

    /// The refresh-action payload, distinct from the switch payload so the
    /// click handler routes it to a user-initiated retry rather than a switch.
    private func refreshUserInfo(provider: Provider, targetID: UUID?) -> [String: Any] {
        var info: [String: Any] = [
            NotificationSwitchAction.actionKey: NotificationSwitchAction.refreshActionValue,
            NotificationSwitchAction.providerKey: provider.rawValue
        ]
        if let targetID {
            info[NotificationSwitchAction.targetKey] = targetID.uuidString
        }
        return info
    }

    /// Feedback for a clicked switch action that did not result in a switch —
    /// the user acted on a notification, so silence would read as a break.
    func handleNotificationSwitchOutcome(title: String, body: String) {
        postNotification(
            identifier: "switch-outcome-\(Int(Date().timeIntervalSince1970))",
            title: title,
            body: body
        )
    }

    func handleResetElapsed(_ alert: ResetAlert) {
        markWindowNotified(
            defaultsKey: notifiedResetsKey,
            profileID: alert.profileID,
            windowID: alert.windowID,
            date: alert.resetDate
        )
        postNotification(
            identifier: "reset-\(alert.profileID.uuidString)-\(alert.windowID)-\(Int(alert.resetDate.timeIntervalSince1970))",
            title: "\(alert.profileLabel): \(alert.windowLabel) quota likely back",
            body: "The \(alert.provider.displayName) \(alert.windowLabel) limit window has rolled over since the last reading. Switch the CLI to \(alert.profileLabel) to keep using included usage.",
            categoryIdentifier: NotificationSwitchAction.categoryThisAccount,
            userInfo: switchUserInfo(provider: alert.provider, targetID: alert.profileID)
        )
    }

    /// `onAnswer` runs on the main actor once macOS has an answer, which is
    /// immediately on every launch after the first.
    func requestAuthorization(onAnswer: @escaping @MainActor @Sendable () -> Void) {
        // UNUserNotificationCenter requires a real bundle; guard so an
        // unbundled `swift run` does not crash at startup.
        guard Bundle.main.bundleIdentifier != nil else {
            return
        }
        let center = UNUserNotificationCenter.current()
        center.requestAuthorization(options: [.alert, .sound]) { _, error in
            if let error {
                AppLog.notifications.error("Notification permission request failed: \(error.localizedDescription, privacy: .public)")
            }
            Task { @MainActor in onAnswer() }
        }
        let switchToBest = UNNotificationCategory(
            identifier: NotificationSwitchAction.categoryBest,
            actions: [
                UNNotificationAction(identifier: NotificationSwitchAction.actionID, title: "Switch to Best Account")
            ],
            intentIdentifiers: []
        )
        let switchToThisAccount = UNNotificationCategory(
            identifier: NotificationSwitchAction.categoryThisAccount,
            actions: [
                UNNotificationAction(identifier: NotificationSwitchAction.actionID, title: "Switch to This Account")
            ],
            intentIdentifiers: []
        )
        let refreshNow = UNNotificationCategory(
            identifier: NotificationSwitchAction.categoryRefresh,
            actions: [
                UNNotificationAction(identifier: NotificationSwitchAction.refreshActionID, title: "Refresh Now")
            ],
            intentIdentifiers: []
        )
        let renewLogin = UNNotificationCategory(
            identifier: NotificationSwitchAction.categoryRenew,
            actions: [
                UNNotificationAction(identifier: NotificationSwitchAction.renewActionID, title: "Renew")
            ],
            intentIdentifiers: []
        )
        let useCheaperMode = UNNotificationCategory(
            identifier: NotificationSwitchAction.categoryBudget,
            actions: [
                UNNotificationAction(identifier: NotificationSwitchAction.budgetActionID, title: "Use Cheaper Mode")
            ],
            intentIdentifiers: []
        )
        let parkSessions = UNNotificationAction(
            identifier: NotificationSwitchAction.parkActionID,
            title: "Park Sessions"
        )
        let park = UNNotificationCategory(
            identifier: NotificationSwitchAction.categoryPark,
            actions: [parkSessions],
            intentIdentifiers: []
        )
        let parkOrSwitch = UNNotificationCategory(
            identifier: NotificationSwitchAction.categoryParkOrSwitch,
            actions: [
                UNNotificationAction(identifier: NotificationSwitchAction.actionID, title: "Switch to Best Account"),
                parkSessions
            ],
            intentIdentifiers: []
        )
        center.setNotificationCategories([
            switchToBest, switchToThisAccount, refreshNow, renewLogin, useCheaperMode, park, parkOrSwitch
        ])
    }

    /// Per-window near-limit alerts. Session (5h) windows only notify when the
    /// user opts in — heavy sessions would fire on every burn-down.
    /// Each window re-arms once it drops back below the warning band.
    func handleThresholds(
        snapshot: UsageSnapshot,
        profile: AccountProfile,
        includeSessionWindows: Bool = false,
        advisedTargetID: UUID? = nil
    ) {
        guard Bundle.main.bundleIdentifier != nil else {
            return
        }

        guard snapshot.parseConfidence != .none else {
            return
        }

        rearmRecoveredWindows(snapshot: snapshot, profile: profile)

        let alerts = ThresholdAlertPlanner(includeSessionWindows: includeSessionWindows).alerts(
            snapshot: snapshot,
            profile: profile,
            lastNotified: lastNotifiedRisk
        )
        for alert in alerts {
            lastNotifiedRisk[AlertWindowKey(profileID: alert.profileID, windowID: alert.windowID)] = alert.riskLevel
            postNotification(
                identifier: "usage-\(alert.profileID.uuidString)-\(alert.windowID)-\(alert.riskLevel.rawValue)",
                title: notificationTitle(alert: alert, profile: profile),
                body: notificationBody(alert: alert, snapshot: snapshot, profile: profile),
                categoryIdentifier: NotificationSwitchAction.categoryBest,
                userInfo: switchUserInfo(provider: profile.provider, targetID: advisedTargetID)
            )
        }
    }

    /// Clears dedupe keys for windows that dropped back below the warning
    /// band, without firing anything — used directly for inactive accounts.
    func rearmThresholds(snapshot: UsageSnapshot, profile: AccountProfile) {
        guard snapshot.parseConfidence != .none else {
            return
        }
        rearmRecoveredWindows(snapshot: snapshot, profile: profile)
    }

    private func rearmRecoveredWindows(snapshot: UsageSnapshot, profile: AccountProfile) {
        let currentRisk = thresholdPlanner.currentRisk(snapshot: snapshot, profile: profile)
        for (key, risk) in currentRisk where risk != .warning && risk != .depleted {
            lastNotifiedRisk[key] = nil
        }
    }

    private func notificationTitle(alert: ThresholdAlert, profile: AccountProfile) -> String {
        if alert.riskLevel == .depleted {
            return "\(profile.label): \(alert.windowLabel) limit reached"
        }
        return "\(profile.label): \(alert.windowLabel) \(UsagePercent.leftText(usedPercent: alert.usedPercent))"
    }

    private func notificationBody(alert: ThresholdAlert, snapshot: UsageSnapshot, profile: AccountProfile) -> String {
        var parts = [
            "\(profile.provider.displayName) \(alert.windowLabel) usage is \(alert.riskLevel == .depleted ? "depleted" : "near the limit")."
        ]
        if let reset = alert.resetDescription ?? snapshot.resetDescription {
            parts.append("Resets \(reset).")
        }
        // Ahead of the credit line: it's the actionable sentence, and banners
        // truncate from the end.
        if let hint = ClaudeSavedResetHint.text(
            provider: profile.provider,
            windowID: alert.windowID,
            riskLevel: alert.riskLevel,
            isActiveCLI: profile.isActiveCLI
        ) {
            parts.append(hint)
        }
        if let credit = snapshot.creditStatus {
            parts.append(credit)
        }
        return parts.joined(separator: " ")
    }
}
