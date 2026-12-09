import Foundation

/// What a clicked "Renew" on a "saved login stopped working" notification
/// should do, resolved against the account's CURRENT row actions.
public enum NotificationRenewResolution: Equatable, Sendable {
    /// Start the same login the row's Renew button starts. `activate` is true
    /// only when the account is already the active one, so renewing it never
    /// changes which account the CLI uses.
    case renew(activate: Bool)
    /// The account now needs something a notification button must not do on
    /// its own (log in and switch, switch first, or authorize Keychain access):
    /// open the menu so the user can choose.
    case showAccount
    /// The account was removed or works again.
    case noLongerNeeded
}

/// Resolves a clicked Renew notification action. The notification can sit in
/// Notification Center for hours, during which the user may have renewed,
/// switched to, or removed the account, so the click follows the account's
/// row as it is now. Pure logic so the rules are unit-testable.
public enum NotificationRenewResolver {
    public static func resolve(
        profileExists: Bool,
        isActiveCLI: Bool,
        rowActions: [AccountRowAction]
    ) -> NotificationRenewResolution {
        guard profileExists else {
            return .noLongerNeeded
        }
        if rowActions.contains(.renew) {
            return .renew(activate: isActiveCLI)
        }
        if rowActions.contains(.login) {
            // Logging in an inactive account makes it the active one; only
            // the menu may do that.
            return isActiveCLI ? .renew(activate: true) : .showAccount
        }
        if rowActions.contains(where: needsTheMenu) {
            return .showAccount
        }
        return .noLongerNeeded
    }

    private static func needsTheMenu(_ action: AccountRowAction) -> Bool {
        switch action {
        case .switchCLI, .authorize:
            return true
        case .none, .retry, .login, .renew:
            return false
        }
    }
}
