import Foundation
import LimitLifeboatCore

/// Holds a sign-in the user asked for while the provider is busy, and starts it
/// as soon as the provider is free.
///
/// Opening the menu starts a usage refresh, and that refresh owns the provider
/// for a few seconds. Those are the same seconds in which people click Renew, so
/// refusing the click makes the button look dead.
@MainActor
package final class LoginStartQueue {
    package struct Request: Sendable, Equatable {
        package var profileID: UUID
        package var activateAfterLogin: Bool
        package var notifiesOnLaunchFailure: Bool

        package init(profileID: UUID, activateAfterLogin: Bool, notifiesOnLaunchFailure: Bool) {
            self.profileID = profileID
            self.activateAfterLogin = activateAfterLogin
            self.notifiesOnLaunchFailure = notifiesOnLaunchFailure
        }
    }

    private let wait: BusyProviderWait
    private var requests: [Provider: Request] = [:]
    private var waiters: [Provider: Task<Void, Never>] = [:]

    package init(wait: BusyProviderWait = BusyProviderWait()) {
        self.wait = wait
    }

    deinit {
        waiters.values.forEach { $0.cancel() }
    }

    package func isWaiting(for provider: Provider) -> Bool {
        waiters[provider] != nil
    }

    /// Nothing has started for a waiting request, so a newer click replaces it.
    ///
    /// - Parameters:
    ///   - acquire: takes the provider, or returns nil while it is busy.
    ///   - start: runs once, with the owner from `acquire`, or with nil when the
    ///     provider never became free.
    package func enqueue(
        _ request: Request,
        for provider: Provider,
        acquire: @escaping @MainActor () -> UUID?,
        start: @escaping @MainActor (Request, UUID?) -> Void
    ) {
        requests[provider] = request
        guard waiters[provider] == nil else { return }
        waiters[provider] = Task { @MainActor [weak self, wait] in
            let owner: UUID?
            switch await wait(acquire: acquire) {
            case .acquired(let acquired): owner = acquired
            case .timedOut: owner = nil
            case .blocked, .cancelled: return
            }
            guard let self, let request = self.requests.removeValue(forKey: provider) else { return }
            self.waiters[provider] = nil
            start(request, owner)
        }
    }

    package func cancelAll() {
        waiters.values.forEach { $0.cancel() }
        waiters.removeAll()
        requests.removeAll()
    }
}
