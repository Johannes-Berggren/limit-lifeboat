import Foundation

/// A sign-in that was meant to leave the active account alone, but was still
/// unfinished when the login watcher stopped waiting.
///
/// Finishing it later looks exactly like a login made outside the app, which
/// makes the signed-in account the active one. Remembering the sign-in lets the
/// app put the previous account back instead.
package struct LateSignIn: Sendable, Equatable {
    /// How long after the watcher gave up the sign-in may still finish. Kept
    /// short: a later login to the same account is more likely a deliberate
    /// choice made in a terminal.
    package static let window: TimeInterval = 30 * 60

    package enum Resolution: Sendable, Equatable {
        /// Still unfinished: the active account is unchanged, or the CLI is
        /// signed out, which a login can pass through before it lands.
        case keepWaiting
        /// It finished and took over the CLI: switch back to this account.
        case restore(previousActiveID: UUID)
        /// It no longer applies: too late, or the user moved to another account.
        case discard
    }

    package let profileID: UUID
    package let previousActiveID: UUID
    package let deadline: Date

    /// Nil when there is no other active account to keep.
    package init?(profileID: UUID, previousActiveID: UUID?, now: Date) {
        guard let previousActiveID, previousActiveID != profileID else { return nil }
        self.profileID = profileID
        self.previousActiveID = previousActiveID
        deadline = now.addingTimeInterval(Self.window)
    }

    /// Resolves an active-account observation made outside an app workflow.
    package func resolution(
        oldActiveID: UUID?,
        newActiveID: UUID?,
        now: Date
    ) -> Resolution {
        guard now < deadline,
              oldActiveID == nil || oldActiveID == previousActiveID else {
            return .discard
        }
        switch newActiveID {
        case nil, previousActiveID:
            return .keepWaiting
        case profileID:
            return .restore(previousActiveID: previousActiveID)
        default:
            return .discard
        }
    }
}

/// What a sign-in started from the app did, as recorded in the event log.
package enum SignInResult: String, Sendable, Equatable {
    /// Signed in, and the active account stayed active.
    case keptActive
    /// Signed in and made active, as asked.
    case madeActive
    /// Signed in and made active, although the active account should have stayed.
    case couldNotKeepActive
    case timedOut
    case authorizationRequired
    case cancelled
    case failed

    /// - Parameter workflowStatus: the login watcher's own status string.
    package init(
        workflowStatus: String,
        activateAfterLogin: Bool,
        previousActiveID: UUID?,
        activeID: UUID?
    ) {
        switch workflowStatus {
        case "completed":
            if activateAfterLogin {
                self = .madeActive
            } else {
                self = activeID == previousActiveID ? .keptActive : .couldNotKeepActive
            }
        case "timeout": self = .timedOut
        case "authorization_required": self = .authorizationRequired
        case "cancelled": self = .cancelled
        default: self = .failed
        }
    }
}
