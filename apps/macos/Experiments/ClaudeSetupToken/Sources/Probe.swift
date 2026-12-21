import Darwin
import Foundation
import LimitLifeboatSharing
import LimitLifeboatCore

/// The manual check sends only read requests to the two existing provider
/// endpoints. Keep the bearer token out of redirects and persistent storage.
private final class ProbeHTTPClient: NSObject, HTTPClienting, URLSessionTaskDelegate {
    private let session: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.urlCredentialStorage = nil
        config.httpCookieStorage = nil
        config.urlCache = nil
        config.timeoutIntervalForResource = 15
        return URLSession(configuration: config)
    }()

    func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        guard request.httpMethod == "GET",
              request.url == ClaudeUsageAPIClient.profileEndpoint || request.url == ClaudeOAuthConstants.usageEndpoint
        else { throw URLError(.unsupportedURL) }

        let (data, response) = try await session.data(for: request, delegate: self)
        guard let http = response as? HTTPURLResponse else { throw URLError(.badServerResponse) }
        return (data, http)
    }

    func urlSession(
        _ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void
    ) {
        completionHandler(nil)
    }
}

@main
enum Probe {
    static func main() async {
        let args = Array(CommandLine.arguments.dropFirst())
        if args == ["--help"] || args.isEmpty {
            print("""
                ClaudeSetupTokenProbe --inventory           Local metadata only
                ClaudeSetupTokenProbe --check <profile-id>  Check a setup token with Anthropic
                ClaudeSetupTokenProbe --session <claude>    Run prompts with temporary named tokens
                Get the local profile ID from limit-lifeboat list --json.
                For --session use the absolute path to the signed Claude Code binary.
                Enter the token only at the hidden terminal prompt.
                """)
            return
        }

        // A manual label never refers to an installed Lifeboat profile.
        if args.first == "--session" || args.first == "--fixture-session" {
            let mode: ClaudeTurn.Mode
            if args.count == 2, args[0] == "--session", isatty(STDIN_FILENO) == 1,
               isatty(STDOUT_FILENO) == 1 {
                mode = .live
            } else if args.count == 3, args[0] == "--fixture-session",
                      let port = UInt16(args[2]), port > 0, isatty(STDIN_FILENO) == 0 {
                mode = .fixture(port)
            } else {
                fail("Use --session in a private terminal with the absolute path to Claude Code.")
            }
            do {
                let turn = try ClaudeTurn(binary: args[1], mode: mode)
                var session = NamedSession()
                session.interact(turn: turn, readToken: readToken)
            } catch {
                fail("Check the signed Claude Code path and unset conflicting provider credentials or overrides.")
            }
            return
        }

        do {
            let repository = try ProfileRepository()
            let profiles = try repository.readProfiles().filter { $0.provider == .claude }
            if args == ["--inventory"] {
                let memberships = profiles.compactMap(ClaudeMembership.init(profile:))
                let snapshots = try repository.readUsageSnapshots()
                let recent = profiles.filter { profile in
                    guard let snapshot = snapshots[profile.id], snapshot.provider == .claude,
                          !snapshot.windows.isEmpty else { return false }
                    return !snapshot.isStale()
                }
                print("Claude profiles with both IDs: \(memberships.count)/\(profiles.count)")
                print("Claude profiles with recent local usage: \(recent.count)/\(profiles.count)")
                return
            }

            guard args.count == 2, args[0] == "--check", let id = UUID(uuidString: args[1]) else {
                fail("Invalid arguments. Run with --help.")
            }
            guard let profile = profiles.first(where: { $0.id == id }),
                  let membership = ClaudeMembership(profile: profile) else {
                fail("Select a saved Claude profile with both account and organization IDs.")
            }
            guard let token = readToken() else {
                fail("A local terminal and a nonempty setup token are required.")
            }
            let check = SetupTokenCheck(client: ClaudeUsageAPIClient(httpClient: ProbeHTTPClient()))
            let outcome = await check.check(token: token, expected: membership)
            print(outcome.rawValue)
            if outcome != .verified { exit(2) }
        } catch {
            fail("Could not read the local Lifeboat store.")
        }
    }

    private static func readToken() -> String? {
        var buffer = [CChar](repeating: 0, count: 4096)
        defer { _ = buffer.withUnsafeMutableBytes { memset_s($0.baseAddress!, $0.count, 0, $0.count) } }
        let size = buffer.count
        guard readpassphrase("Setup token for Anthropic (hidden): ", &buffer, size, RPP_REQUIRE_TTY) != nil,
              let length = buffer.firstIndex(of: 0), length > 0, length < size - 1 else { return nil }
        return String(validatingUTF8: buffer)
    }

    private static func fail(_ reason: String) -> Never {
        FileHandle.standardError.write(Data((reason + "\n").utf8))
        exit(1)
    }
}
