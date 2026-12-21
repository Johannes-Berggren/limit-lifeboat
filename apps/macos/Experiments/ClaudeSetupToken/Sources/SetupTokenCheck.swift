import Foundation
import LimitLifeboatCore

/// Local profile IDs differ across installations. Even an exact account UUID
/// isn't sufficient when the subscriber also has a seat in another organization.
struct ClaudeMembership: Equatable {
    let account: UUID
    let organization: UUID

    init?(_ identity: AccountIdentity?) {
        guard let account = identity?.accountID.flatMap(UUID.init(uuidString:)),
              let organization = identity?.organizationID.flatMap(UUID.init(uuidString:)) else {
            return nil
        }
        self.account = account
        self.organization = organization
    }

    init?(profile: AccountProfile) {
        guard profile.provider == .claude else { return nil }
        self.init(profile.identity)
    }
}

struct SetupTokenCheck {
    enum Outcome: String {
        case invalidInput = "Expected a Claude OAuth access token."
        case missingIdentity = "Anthropic did not return both account and organization IDs."
        case mismatch = "The account or organization does not match the selected profile."
        case profileDenied = "This token cannot read the profile. Membership is unverified."
        case rejected = "Anthropic rejected the credential. No refresh was attempted."
        case unavailable = "Could not complete verification. The result is inconclusive."
        case throttled = "Rate limited. Try later."
        case usageDenied = "Membership matched. Access to usage was denied."
        case noWindows = "Membership matched. No recognizable usage windows were returned."
        case verified = "Membership matched and usage windows are readable."
    }

    let client: ClaudeUsageAPIClient

    // Format is only a guard against pasting an unrelated secret. Even
    // 'claude auth status' accepts a made-up token without contacting anyone.
    static func isPlausible(_ token: String) -> Bool {
        let prefix = "sk-ant-oat01-"
        return token.hasPrefix(prefix) && token.utf8.count > prefix.utf8.count && token.utf8.count < 4095
            && token.utf8.allSatisfy { (33...126).contains($0) }
    }

    func check(token: String, expected: ClaudeMembership) async -> Outcome {
        guard Self.isPlausible(token) else { return .invalidInput }
        do {
            let info = try await client.fetchAccountInfo(accessToken: token)
            guard let actual = ClaudeMembership(info.identity) else { return .missingIdentity }
            guard actual == expected else { return .mismatch }

            do {
                let usage = try await client.fetchUsage(accessToken: token)
                return usage.windows.isEmpty ? .noWindows : .verified
            } catch ClaudeUsageAPIError.forbidden {
                return .usageDenied
            }
        } catch ClaudeUsageAPIError.forbidden {
            return .profileDenied
        } catch ClaudeUsageAPIError.unauthorized {
            return .rejected
        } catch ClaudeUsageAPIError.rateLimited {
            return .throttled
        } catch {
            // Never log the request, the response body or an underlying error.
            return .unavailable
        }
    }
}
