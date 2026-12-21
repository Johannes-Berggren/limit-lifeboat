import Foundation
import LimitLifeboatCore
import XCTest
@testable import ClaudeSetupTokenProbe

final class SetupTokenCheckTests: XCTestCase {
    private let account = UUID()
    private let organization = UUID()
    private let token = "sk-ant-oat01-only-a-fixture"

    private var identity: AccountIdentity {
        AccountIdentity(
            email: "person@example.invalid",
            organizationID: organization.uuidString,
            accountID: account.uuidString,
            source: .claudeCodeUsage
        )
    }

    private func profile(accountID: String, orgID: String) -> String {
        """
        {"account":{"email":"person@example.invalid","uuid":"\(accountID)"},"organization":{"uuid":"\(orgID)"}}
        """
    }

    private var matching: String {
        profile(accountID: account.uuidString.lowercased(), orgID: organization.uuidString.lowercased())
    }

    func testLocalMembershipRequiresClaudeAndBothStableIDs() {
        var saved = AccountProfile(provider: .codex, label: "Test", identity: identity)
        XCTAssertNil(ClaudeMembership(profile: saved))
        saved.provider = .claude
        XCTAssertNotNil(ClaudeMembership(profile: saved))
        saved.identity?.accountID = nil
        XCTAssertNil(ClaudeMembership(profile: saved))
        saved.identity = identity
        saved.identity?.organizationID = "not-a-uuid"
        XCTAssertNil(ClaudeMembership(profile: saved))
    }

    func testWrongSecretIsNeverSent() async throws {
        for input in ["", "sk-ant-ort01-refresh", "sk-ant-oat01-", token + "\n", token + "\0"] {
            try await verify(input: input, replies: [], expected: .invalidInput)
        }
    }

    func testSameEmailAndAccountButDifferentOrganizationStopsBeforeUsage() async throws {
        let other = profile(accountID: account.uuidString, orgID: UUID().uuidString)
        try await verify(replies: [(200, other)], expected: .mismatch)
    }

    func testSameOrganizationButDifferentAccountStopsBeforeUsage() async throws {
        let other = profile(accountID: UUID().uuidString, orgID: organization.uuidString)
        try await verify(replies: [(200, other)], expected: .mismatch)
    }

    func testMissingIDsCannotBeReplacedByEmailOrPlan() async throws {
        let incomplete = profile(accountID: account.uuidString, orgID: "")
        try await verify(replies: [(200, incomplete)], expected: .missingIdentity)
        try await verify(replies: [(200, "{}")], expected: .missingIdentity)
    }

    func testRefusedOrInconclusiveProfileNeverAdvancesToUsage() async throws {
        try await verify(replies: [(401, "{}")], expected: .rejected)
        try await verify(replies: [(401, #"{"error":"insufficient_scope"}"#)], expected: .profileDenied)
        try await verify(replies: [(403, "{}")], expected: .profileDenied)
        try await verify(replies: [(429, "{}")], expected: .throttled)
        try await verify(replies: [(200, "invalid")], expected: .unavailable)
        try await verify(replies: [(302, "")], expected: .unavailable)
    }

    func testVerifiedMembershipAndUsageAreSeparateCapabilities() async throws {
        let usage = #"{"five_hour":{"utilization":17.0}}"#
        try await verify(replies: [(200, matching), (200, usage)], expected: .verified)
        try await verify(replies: [(200, matching), (200, "{}")], expected: .noWindows)
        try await verify(replies: [(200, matching), (403, "{}")], expected: .usageDenied)
        try await verify(replies: [(200, matching), (401, "{}")], expected: .rejected)
        try await verify(replies: [(200, matching), (429, "{}")], expected: .throttled)
    }

    private func verify(
        input: String? = nil, replies: [(Int, String)], expected: SetupTokenCheck.Outcome,
        file: StaticString = #filePath, line: UInt = #line
    ) async throws {
        let http = FixtureHTTP(replies)
        let probe = SetupTokenCheck(client: ClaudeUsageAPIClient(httpClient: http))
        let target = try XCTUnwrap(ClaudeMembership(identity))
        let result = await probe.check(token: input ?? token, expected: target)
        XCTAssertEqual(result, expected, file: file, line: line)
        let requests = await http.requests
        let urls = [ClaudeUsageAPIClient.profileEndpoint, ClaudeOAuthConstants.usageEndpoint]
        XCTAssertEqual(requests.compactMap(\.url), Array(urls.prefix(replies.count)), file: file, line: line)
        for request in requests {
            XCTAssertEqual(request.httpMethod, "GET")
            XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer \(token)")
        }
    }
}

private actor FixtureHTTP: HTTPClienting {
    var requests = [URLRequest]()
    private var replies: [(Int, String)]

    init(_ replies: [(Int, String)]) { self.replies = replies }

    func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        requests.append(request)
        guard let url = request.url, !replies.isEmpty else { throw URLError(.badURL) }
        let (status, body) = replies.removeFirst()
        let response = HTTPURLResponse(url: url, statusCode: status, httpVersion: nil, headerFields: nil)!
        return (Data(body.utf8), response)
    }
}
