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

    private let pollInterval: Duration
    private let maximumAttempts: Int
    private var requests: [Provider: Request] = [:]
    private var waiters: [Provider: Task<Void, Never>] = [:]

    /// Waits for at most two minutes by default: longer than a refresh that runs
    /// into network timeouts, short enough that Terminal never opens long after
    /// the user has moved on.
    package init(pollInterval: Duration = .milliseconds(100), maximumAttempts: Int = 1_200) {
        self.pollInterval = pollInterval
        self.maximumAttempts = maximumAttempts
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
        waiters[provider] = Task { @MainActor [weak self, pollInterval, maximumAttempts] in
            var owner: UUID?
            for _ in 0..<maximumAttempts {
                try? await Task.sleep(for: pollInterval)
                // Checked before acquiring: a cancelled wait must not take the
                // provider with nobody left to release it.
                guard !Task.isCancelled, self != nil else { return }
                owner = acquire()
                if owner != nil { break }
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
