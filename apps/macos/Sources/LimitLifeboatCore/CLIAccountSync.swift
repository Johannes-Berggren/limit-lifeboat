import Foundation

/// What the app should do with the account currently logged into a provider's CLI.
public enum CLIAccountSyncAction: Equatable, Sendable {
    /// The CLI identity matched this existing profile; mark it active.
    case activate(UUID)
    /// No identity match, but this identity-less profile of the same provider
    /// can take on the CLI identity.
    case adopt(UUID)
    /// No candidate profile exists; register a new one for this identity.
    case create
    /// No CLI login is present for this provider.
    case deactivateAll
}

/// What a Claude login's own credential says about whose it is, as opposed
/// to `~/.claude.json`, which every running Claude Code process can rewrite.
public struct ClaudeCredentialEvidence: Equatable, Sendable {
    /// The single-use refresh-token generation (`ClaudeRefreshChainFingerprint`).
    public var refreshChainFingerprint: String?
    /// The plan Claude Code recorded inside the credential item
    /// (`subscriptionType|rateLimitTier`). It survives rotation and tells two
    /// organizations of one Anthropic account apart when their plans differ.
    public var planKey: String?

    public init(refreshChainFingerprint: String? = nil, planKey: String? = nil) {
        self.refreshChainFingerprint = refreshChainFingerprint
        self.planKey = planKey
    }

    public init(snapshot: CredentialSnapshot?) {
        let credentials = snapshot?.items
            .first(where: { $0.kind == .keychainJSONFields })
            .flatMap { ClaudeOAuthCredentials(claudeAiOauthJSON: $0.contents) }
        self.init(
            refreshChainFingerprint: ClaudeRefreshChainFingerprint.make(credentials: credentials),
            planKey: credentials?.planKey
        )
    }
}

/// Pure decision logic mapping the current CLI login onto the profile list.
/// Deliberately has no fallback guessing: an identity either matches a
/// profile, adopts a placeholder, or gets a new profile — usage is never
/// attributed to an account it might not belong to.
public struct CLIAccountSyncPlanner: Sendable {
    public init() {}

    public func plan(
        provider: Provider,
        currentIdentity: AccountIdentity?,
        profiles: [AccountProfile],
        liveCredentialFingerprint: String? = nil,
        storedCredentialFingerprints: [UUID: String] = [:],
        profilesWithStoredCredentials: Set<UUID> = [],
        liveClaudeEvidence: ClaudeCredentialEvidence? = nil,
        storedClaudeEvidence: [UUID: ClaudeCredentialEvidence] = [:]
    ) -> CLIAccountSyncAction {
        guard currentIdentity != nil || liveCredentialFingerprint != nil else {
            return .deactivateAll
        }

        let providerProfiles = profiles.filter { $0.provider == provider }

        if let liveCredentialFingerprint {
            // Two profiles can share one Anthropic account (same accountID under
            // different organizations) and therefore hold byte-identical stored
            // chains. A blind `.first` fingerprint match could activate the
            // wrong sibling and cross-write its chain. Prefer the sibling whose
            // identity matches the live login (org-aware), then the one already
            // marked active, before falling back to declaration order.
            let fingerprintMatches = providerProfiles.filter {
                storedCredentialFingerprints[$0.id] == liveCredentialFingerprint
            }
            let identityMatch = fingerprintMatches.first { candidate in
                guard let currentIdentity else { return false }
                return candidate.identity?.matches(currentIdentity) == true
            }
            if let chosen = identityMatch
                ?? fingerprintMatches.first(where: { $0.isActiveCLI })
                ?? fingerprintMatches.first {
                return .activate(chosen.id)
            }
        }

        // The whole-snapshot fingerprint also covers `~/.claude.json`, so a
        // Claude Code process rewriting its account fields breaks that match
        // without any change to the credential. The refresh-token generation
        // is the credential itself: whoever holds it owns the live login,
        // whatever the file now says.
        if let liveChain = liveClaudeEvidence?.refreshChainFingerprint {
            let chainMatches = providerProfiles.filter {
                storedClaudeEvidence[$0.id]?.refreshChainFingerprint == liveChain
            }
            let identityMatch = chainMatches.first { candidate in
                guard let currentIdentity else { return false }
                return candidate.identity?.matches(currentIdentity) == true
            }
            if let chosen = identityMatch
                ?? chainMatches.first(where: { $0.isActiveCLI })
                ?? chainMatches.first {
                return .activate(chosen.id)
            }
        }

        if let currentIdentity {
            let identityMatches = providerProfiles.filter {
                $0.identity?.matches(currentIdentity) == true
            }
            if let match = identityMatches.first {
                return .activate(
                    planDisambiguatedSibling(
                        identity: currentIdentity,
                        identityMatches: identityMatches,
                        providerProfiles: providerProfiles,
                        livePlanKey: liveClaudeEvidence?.planKey,
                        storedClaudeEvidence: storedClaudeEvidence
                    )?.id ?? match.id
                )
            }
        }

        if let placeholder = providerProfiles.first(where: {
            $0.identity == nil && !profilesWithStoredCredentials.contains($0.id)
        }) {
            return .adopt(placeholder.id)
        }

        return .create
    }

    /// A freshly rotated credential matches no saved generation, so only the
    /// file's identity is left, and for one Anthropic account with several
    /// organizations that file can name the wrong one: a Claude Code session
    /// started under another organization rewrites it after a switch. Before
    /// trusting it, ask the credential: when exactly one profile of that
    /// account saved the plan the live credential carries, it is the owner.
    private func planDisambiguatedSibling(
        identity: AccountIdentity,
        identityMatches: [AccountProfile],
        providerProfiles: [AccountProfile],
        livePlanKey: String?,
        storedClaudeEvidence: [UUID: ClaudeCredentialEvidence]
    ) -> AccountProfile? {
        guard let livePlanKey, let accountID = identity.accountID else { return nil }
        let siblings = providerProfiles.filter { $0.identity?.accountID == accountID }
        guard siblings.count > 1 else { return nil }
        let planMatches = siblings.filter {
            storedClaudeEvidence[$0.id]?.planKey == livePlanKey
        }
        if planMatches.count == 1 {
            return planMatches[0]
        }
        return identityMatches.first { candidate in
            planMatches.contains(where: { $0.id == candidate.id })
        }
    }
}

public enum ClaudeObservationTrust {
    /// The live credential was placed with `owner` on its own evidence, but
    /// `~/.claude.json` names someone else: a Claude Code process rewrote it.
    /// Returns the observation without that file's identity, carrying the
    /// owner's saved account fields instead, so neither the owner's identity
    /// nor its saved snapshot picks up another organization.
    /// Returns nil when the file agrees with the owner (nothing to correct).
    public static func correcting(
        _ observation: LiveCredentialObservation,
        owner: AccountProfile,
        ownerStoredSnapshot: CredentialSnapshot?
    ) -> LiveCredentialObservation? {
        guard observation.provider == .claude,
              let fileIdentity = observation.identity,
              let ownerIdentity = owner.identity,
              !ownerIdentity.matches(fileIdentity) else {
            return nil
        }
        var corrected = observation
        corrected.identity = nil
        if var snapshot = observation.snapshot {
            snapshot.items.removeAll { $0.relativePath == claudeAccountFile }
            if let saved = ownerStoredSnapshot?.items.first(where: {
                $0.relativePath == claudeAccountFile
            }) {
                snapshot.items.append(saved)
            }
            corrected.snapshot = snapshot
            corrected.credentialFingerprint = CredentialFingerprint.make(for: snapshot)
        }
        return corrected
    }

    static let claudeAccountFile = ".claude.json"
}
