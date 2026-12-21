import Foundation
import LimitLifeboatSharing
import XCTest
@testable import ClaudeSetupTokenProbe

final class NamedSessionTests: XCTestCase {
    private let first = SyntheticToken.personal.value
    private let second = SyntheticToken.team.value
    private var session = NamedSession()

    private func command(_ line: String, input token: String? = nil) -> String {
        session.handle(line, input: { token }, launch: { _, _ in
            XCTFail("Unexpected launch")
            return ""
        })
    }

    private func selected(_ name: String) -> String? {
        var selected: String?
        let output = session.handle("run \(name)", input: { nil }) { label, token in
            XCTAssertEqual(label, name)
            selected = token
            return "answer"
        }
        XCTAssertFalse(output.contains("sk-ant-"))
        return selected
    }

    func testOnlyExplicitNamesLaunchAndReplacementIsLocalToOneName() {
        XCTAssertEqual(command("list"), "No names.")
        XCTAssertEqual(command("run"), NamedSession.help)
        XCTAssertEqual(command("add office", input: second), "Added office (unverified).")
        XCTAssertEqual(command("add home", input: first), "Added home (unverified).")
        XCTAssertEqual(command("list"), "home (unverified)\noffice (unverified)")
        XCTAssertEqual(selected("home"), first)
        XCTAssertEqual(selected("office"), second)
        XCTAssertNil(selected("off"))
        XCTAssertTrue(command("replace office", input: first).hasPrefix("Replaced"))
        XCTAssertEqual(selected("office"), first)
        XCTAssertTrue(command("remove office").hasPrefix("Removed"))
        XCTAssertNil(selected("office"))
        XCTAssertEqual(selected("home"), first)
        var freshSession = NamedSession()
        XCTAssertEqual(freshSession.handle("list", input: { nil }, launch: { _, _ in "" }), "No names.")
    }

    func testTyposAndDuplicatesNeverReadATokenOrLaunch() {
        _ = command("add home", input: first)
        for line in ["add home", "replace missing", "add Home", "add --help", "add a/b", "run home --debug",
                     "add \(first)", "add a\u{1b}", "add \(String(repeating: "x", count: 49))", "add home \(second)"] {
            let output = session.handle(line, input: {
                XCTFail("Unexpected credential prompt")
                return self.second
            }, launch: { _, _ in
                XCTFail("Unexpected launch")
                return ""
            })
            XCTAssertFalse(output.contains("sk-ant-"))
        }
        XCTAssertEqual(selected("home"), first)
    }

    func testBadReplacementLeavesWorkingSelectionIntact() {
        _ = command("add home", input: first)
        for bad in [nil, "", "sk-ant-ort01-refresh", "sk-ant-api03-key", "sk-ant-oat01-", first + " ",
                    first + "\n", first + "\0", first + "🍏", first + String(repeating: "x", count: 4095)] {
            XCTAssertEqual(command("replace home", input: bad), "Invalid setup token. Nothing changed.")
            XCTAssertEqual(selected("home"), first)
        }
    }

    func testRejectionForgetsOnlyThatNameAndFailureNeverRetries() {
        _ = command("add home", input: first)
        _ = command("add office", input: second)
        var attempts = 0
        for error in [ClaudeTurn.Failure.conflict, .unavailable, .rejected] {
            XCTAssertEqual(selected("home"), first)
            let output = session.handle("run home", input: { nil }) { _, token in
                attempts += 1
                XCTAssertEqual(token, self.first)
                throw error
            }
            XCTAssertFalse(output.contains("sk-ant-"))
        }
        XCTAssertEqual(attempts, 3)
        XCTAssertNil(selected("home"))
        XCTAssertEqual(selected("office"), second)
    }

    func testRejectsConflictingCredentialsAndUntrustedExecutables() {
        for key in ["ANTHROPIC_API_KEY", "ANTHROPIC_AUTH_TOKEN", "ANTHROPIC_BASE_URL", "ANTHROPIC_PROFILE",
                    "CLAUDE_CODE_OAUTH_TOKEN", "CLAUDE_CODE_OAUTH_TOKEN_FILE_DESCRIPTOR",
                    "CLAUDE_CODE_USE_VERTEX", "CLAUDE_CODE_USE_BEDROCK", "CLAUDE_CODE_USE_FOUNDRY"] {
            XCTAssertThrowsError(try ClaudeTurn.checkConflicts([key: "1"]))
        }
        XCTAssertNoThrow(try ClaudeTurn.checkConflicts(["HOME": "/tmp", "PATH": "/bin"]))
        for binary in ["claude", "/bin/sh", "/nonexistent"] {
            XCTAssertThrowsError(try ClaudeTurn(binary: binary, mode: .live, environment: [:]))
        }
    }

    func testLiveChildUsesOnlyExplicitCredentialAndIsolatedHome() throws {
        let home = URL(fileURLWithPath: "/tmp/isolated")
        let env = try ClaudeTurn.childEnvironment(home: home, token: first, mode: .live)
        XCTAssertEqual(env["HOME"], home.path)
        XCTAssertEqual(env["CFFIXED_USER_HOME"], home.path)
        XCTAssertEqual(env["TMPDIR"], home.path)
        XCTAssertEqual(env["CLAUDE_CONFIG_DIR"], home.appendingPathComponent("config").path)
        XCTAssertEqual(env["CLAUDE_CODE_OAUTH_TOKEN"], first)
        XCTAssertEqual(env.values.filter { $0.contains("sk-ant-") }.count, 1)
        XCTAssertTrue(env.keys.allSatisfy { !$0.hasPrefix("ANTHROPIC_") && !$0.contains("PROXY") })
        XCTAssertFalse(ClaudeTurn.arguments.joined().contains("sk-ant-"))
        XCTAssertTrue(ClaudeTurn.arguments.contains("--no-session-persistence"))
        XCTAssertThrowsError(try ClaudeTurn.childEnvironment(home: home, token: "", mode: .live))
    }

    func testOnlyCannedFixtureValuesCanBeSentToLoopback() throws {
        let home = URL(fileURLWithPath: "/tmp/isolated")
        let env = try ClaudeTurn.childEnvironment(home: home, token: first, mode: .fixture(8123))
        XCTAssertEqual(env["ANTHROPIC_BASE_URL"], "http://127.0.0.1:8123")
        XCTAssertThrowsError(try ClaudeTurn.childEnvironment(home: home, token: first + "x", mode: .fixture(8123)))
        XCTAssertThrowsError(try ClaudeTurn.childEnvironment(home: home, token: first, mode: .fixture(0)))
    }

    func testStatusMustConfirmTokenSelectionBeforeInference() throws {
        let good = Data(#"{"authMethod":"oauth_token","loggedIn":true}"#.utf8)
        try ClaudeTurn.checkSelection(.init(code: 0, data: good))
        XCTAssertThrowsError(try ClaudeTurn.checkSelection(.init(code: 1, data: good)))
        for bad in ["{}", #"{"authMethod":"api_key","loggedIn":true}"#,
                    #"{"authMethod":"claude.ai","loggedIn":true}"#, #"{"authMethod":"oauth_token","loggedIn":false}"#] {
            XCTAssertThrowsError(try ClaudeTurn.checkSelection(.init(code: 0, data: Data(bad.utf8))))
        }
    }

    func testOnlySuccessfulAnswerTextReachesTheTerminal() throws {
        let ok = Data(#"{"type":"result","is_error":false,"result":"yes\u001b","other":"private"}"#.utf8)
        XCTAssertEqual(try ClaudeTurn.answer(.init(code: 0, data: ok)), "yes")
        XCTAssertThrowsError(try ClaudeTurn.answer(.init(code: 1, data: ok)))
        let denied = Data(#"{"type":"result","is_error":true,"api_error_status":401,"result":"private"}"#.utf8)
        XCTAssertThrowsError(try ClaudeTurn.answer(.init(code: 1, data: denied))) { error in
            XCTAssertEqual(error as? ClaudeTurn.Failure, .rejected)
        }
        for bad in ["garbage", "{}", #"{"type":"result","is_error":true,"result":"private"}"#,
                    #"{"type":"result","is_error":false,"result":"sk-ant-oat01-fixture"}"#] {
            XCTAssertThrowsError(try ClaudeTurn.answer(.init(code: 0, data: Data(bad.utf8))))
        }
    }
}
