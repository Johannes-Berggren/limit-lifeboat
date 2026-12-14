import Foundation

/// Why a saved Claude login can no longer be renewed.
public enum ClaudeLoginLoss: String, Equatable, Sendable {
    /// Anthropic refused the saved refresh token.
    case refused
    /// The saved login passed the fixed expiry Anthropic gave it. Known on
    /// this Mac without asking the server.
    case expired
}

/// Remembers which saved Claude logins can no longer be renewed, keyed by the
/// refresh-token generation that was lost, and why.
///
/// Once Anthropic answers a stored refresh token with a terminal rejection, or
/// the login passes its fixed expiry, no later attempt with that same token
/// can succeed. Without this record every scheduled cycle starts over: it
/// reads the expired access token, defers, queues a recovery, and spends
/// another doomed request, while the row flickers back to "Usage paused"
/// instead of saying the login is gone.
///
/// A mark only applies while the profile still holds the generation it was
/// made for. A new login or capture gives the profile a different generation,
/// which clears the mark. Values are short SHA-256 prefixes of the refresh
/// token (see `ClaudeRefreshChainFingerprint`), never token bytes.
public struct DeadLoginChains: Equatable, Sendable {
    /// Enough of the digest to tell generations apart without persisting the
    /// whole hash.
    static let storedPrefixLength = 32

    private struct Mark: Equatable, Sendable {
        var chain: String
        var loss: ClaudeLoginLoss
    }

    private var marks: [UUID: Mark]

    public init() {
        self.marks = [:]
    }

    /// Records that `chainFingerprint` can no longer be renewed for
    /// `profileID`.
    /// - Returns: true when this is news, so the caller tells the user once.
    ///   The first reason recorded for a generation stands.
    @discardableResult
    public mutating func markDead(
        profileID: UUID,
        chainFingerprint: String?,
        loss: ClaudeLoginLoss
    ) -> Bool {
        guard let key = Self.key(chainFingerprint) else { return false }
        guard marks[profileID]?.chain != key else { return false }
        marks[profileID] = Mark(chain: key, loss: loss)
        return true
    }

    /// Why the profile's current generation can no longer be renewed, or nil
    /// when it can. Drops a mark the profile has moved past.
    public mutating func loss(
        profileID: UUID,
        currentChainFingerprint: String?
    ) -> ClaudeLoginLoss? {
        guard let mark = marks[profileID] else { return nil }
        guard let current = Self.key(currentChainFingerprint) else {
            // The stored copy could not be read yet; keep the mark and let the
            // caller fall through to a normal read.
            return nil
        }
        if current == mark.chain {
            return mark.loss
        }
        marks[profileID] = nil
        return nil
    }

    public mutating func forget(profileID: UUID) {
        marks[profileID] = nil
    }

    public var isEmpty: Bool { marks.isEmpty }

    /// String-keyed form for `UserDefaults`: `"<reason>:<chain prefix>"`.
    public var propertyList: [String: String] {
        Dictionary(uniqueKeysWithValues: marks.map {
            ($0.key.uuidString, "\($0.value.loss.rawValue):\($0.value.chain)")
        })
    }

    /// Reads `propertyList`. A bare chain prefix, as the first builds wrote
    /// it, was always a refusal.
    public init(propertyList: [String: Any]?) {
        var marks: [UUID: Mark] = [:]
        for (rawID, rawValue) in propertyList ?? [:] {
            guard let id = UUID(uuidString: rawID),
                  let value = rawValue as? String else {
                continue
            }
            let parts = value.split(separator: ":", maxSplits: 1, omittingEmptySubsequences: false)
            let loss: ClaudeLoginLoss
            let chain: Substring
            if parts.count == 2 {
                guard let parsed = ClaudeLoginLoss(rawValue: String(parts[0])) else { continue }
                loss = parsed
                chain = parts[1]
            } else {
                loss = .refused
                chain = Substring(value)
            }
            guard let key = Self.key(String(chain)) else { continue }
            marks[id] = Mark(chain: key, loss: loss)
        }
        self.marks = marks
    }

    private static func key(_ fingerprint: String?) -> String? {
        guard let fingerprint, !fingerprint.isEmpty else { return nil }
        return String(fingerprint.prefix(storedPrefixLength))
    }
}

public enum ClaudeLoginLossPolicy {
    /// Why this failure means the saved login can never be renewed, or nil
    /// when a later attempt could still work. Anthropic refusing the saved
    /// refresh token and the login passing its fixed expiry both qualify; a
    /// network failure, a busy lock or a non-terminal rejection says nothing
    /// final about the token.
    public static func loss(after error: ClaudeAccountUsageFetchError) -> ClaudeLoginLoss? {
        guard case .refreshFailed(let underlying) = error,
              let oauthError = underlying as? ClaudeOAuthError else {
            return nil
        }
        switch oauthError {
        case .refreshRejected:
            return oauthError.requiresLogin ? .refused : nil
        case .refreshTokenExpired:
            return .expired
        case .missingRefreshToken, .refreshSuppressed, .network, .malformedResponse:
            return nil
        }
    }
}
