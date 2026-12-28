import Foundation

/// Waits for a provider that is busy with something short, such as the usage
/// refresh that opening the menu starts.
package struct BusyProviderWait: Sendable {
    package enum Outcome: Sendable, Equatable {
        /// The provider is taken for the caller, who has to release this owner.
        case acquired(UUID)
        /// Something is running that waiting will not get past.
        case blocked
        case timedOut
        case cancelled
    }

    private let pollInterval: Duration
    private let maximumAttempts: Int

    /// Waits for at most two minutes by default: longer than a refresh that runs
    /// into network timeouts, short enough that nothing happens long after the
    /// user has moved on.
    package init(pollInterval: Duration = .milliseconds(100), maximumAttempts: Int = 1_200) {
        self.pollInterval = pollInterval
        self.maximumAttempts = maximumAttempts
    }

    /// - Parameters:
    ///   - isBlocked: checked before every attempt.
    ///   - acquire: takes the provider, or returns nil while it is busy.
    @MainActor
    package func callAsFunction(
        unless isBlocked: @MainActor () -> Bool = { false },
        acquire: @MainActor () -> UUID?
    ) async -> Outcome {
        for attempt in 0..<maximumAttempts {
            if attempt > 0 { try? await Task.sleep(for: pollInterval) }
            // Checked before acquiring: a cancelled wait must not take the
            // provider with nobody left to release it.
            if Task.isCancelled { return .cancelled }
            if isBlocked() { return .blocked }
            if let owner = acquire() { return .acquired(owner) }
        }
        return .timedOut
    }
}
