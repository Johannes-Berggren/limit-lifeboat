import Foundation

/// Remembers which saved Claude logins the server has refused, keyed by the
/// refresh-token generation it refused.
///
/// Once Anthropic answers a stored refresh token with a terminal rejection, no
/// later attempt with that same token can succeed. Without this record every
/// scheduled cycle starts over: it reads the expired access token, defers,
/// queues a recovery, and spends another doomed request, while the row
/// flickers back to "Usage paused" instead of saying the login is gone.
///
/// A mark only applies while the profile still holds the generation it was
/// made for. A new login or capture gives the profile a different generation,
/// which clears the mark. Values are short SHA-256 prefixes of the refresh
/// token (see `ClaudeRefreshChainFingerprint`), never token bytes.
public struct DeadLoginChains: Equatable, Sendable {
    /// Enough of the digest to tell generations apart without persisting the
    /// whole hash.
    static let storedPrefixLength = 32

    private var chains: [UUID: String]

    public init(chains: [UUID: String] = [:]) {
        self.chains = chains.mapValues { String($0.prefix(Self.storedPrefixLength)) }
    }

    /// Records that `chainFingerprint` was refused for `profileID`.
    /// - Returns: true when this is news, so the caller tells the user once.
    @discardableResult
    public mutating func markDead(profileID: UUID, chainFingerprint: String?) -> Bool {
        guard let key = Self.key(chainFingerprint) else { return false }
        guard chains[profileID] != key else { return false }
        chains[profileID] = key
        return true
    }

    /// Whether the profile still holds the generation that was refused.
    /// Drops a mark the profile has moved past.
    public mutating func isDead(profileID: UUID, currentChainFingerprint: String?) -> Bool {
        guard let marked = chains[profileID] else { return false }
        guard let current = Self.key(currentChainFingerprint) else {
            // The stored copy could not be read yet; keep the mark and let the
            // caller fall through to a normal read.
            return false
        }
        if current == marked {
            return true
        }
        chains[profileID] = nil
        return false
    }

    public mutating func forget(profileID: UUID) {
        chains[profileID] = nil
    }

    public var isEmpty: Bool { chains.isEmpty }

    /// String-keyed form for `UserDefaults`.
    public var propertyList: [String: String] {
        Dictionary(uniqueKeysWithValues: chains.map { ($0.key.uuidString, $0.value) })
    }

    public init(propertyList: [String: Any]?) {
        var chains: [UUID: String] = [:]
        for (rawID, rawValue) in propertyList ?? [:] {
            guard let id = UUID(uuidString: rawID),
                  let value = rawValue as? String,
                  !value.isEmpty else {
                continue
            }
            chains[id] = value
        }
        self.init(chains: chains)
    }

    private static func key(_ fingerprint: String?) -> String? {
        guard let fingerprint, !fingerprint.isEmpty else { return nil }
        return String(fingerprint.prefix(storedPrefixLength))
    }
}

public enum ClaudeLoginLossPolicy {
    /// True only when Anthropic itself refused the saved refresh token. A
    /// login that merely passed its fixed expiry on this Mac, a network
    /// failure, or a busy lock says nothing about the token on the server.
    public static func serverRejectedChain(_ error: ClaudeAccountUsageFetchError) -> Bool {
        guard case .refreshFailed(let underlying) = error,
              let oauthError = underlying as? ClaudeOAuthError,
              case .refreshRejected = oauthError else {
            return false
        }
        return oauthError.requiresLogin
    }
}
