import XCTest
@testable import LimitLifeboat

final class MacSessionTests: XCTestCase {
    private let link = MacSessionLink(id: "term_one", hostId: "host_desk", threadId: "thr_work", createdAt: 123)
    private let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    private var reader: MacUsageReader { MacUsageReader(executable: directory.appendingPathComponent("bb")) }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: directory)
    }

    func testShortcutOnlyStoresIdentityAndStaysOnItsMac() throws {
        let domain = "MacSessionTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: domain))
        defer { defaults.removePersistentDomain(forName: domain) }
        let terminal = try JSONDecoder().decode(MacSessionLink.Terminal.self, from: Data(metadata().utf8))
        XCTAssertEqual(terminal.title, "Remote Claude")
        XCTAssertEqual(terminal.link, link)
        XCTAssertEqual(terminal.link.reference, "@thread:thr_work")
        terminal.link.save(in: defaults)
        XCTAssertEqual(MacSessionLink.saved(for: "host_desk", in: defaults), link)
        XCTAssertNil(MacSessionLink.saved(for: "host_other", in: defaults))
        let saved = try XCTUnwrap(defaults.data(forKey: "bbTerminal.host_desk"))
        let fields = try XCTUnwrap(JSONSerialization.jsonObject(with: saved) as? [String: Any])
        XCTAssertEqual(Set(fields.keys), ["id", "threadId", "hostId", "createdAt"])
        MacSessionLink.forget(host: "host_desk", in: defaults)
        XCTAssertNil(MacSessionLink.saved(for: "host_desk", in: defaults))
    }

    func testExplicitOpenRechecksTerminalThenOnlyNavigatesToItsThread() async throws {
        try fixture(metadata())
        let terminal = try await reader.terminal(id: link.id, on: link.hostId)
        XCTAssertEqual(try commands(), ["terminal show term_one --json"])
        try await reader.openThread(for: terminal.link)
        XCTAssertEqual(try commands(), [
            "terminal show term_one --json", "terminal show term_one --json", "thread open thr_work --json"
        ])
    }

    func testInvalidInputNeverRunsBB() async throws {
        try fixture(metadata())
        for id in ["term_", "--help", "term_a b", "term_x\n", "term_x;ls", "term_🧭"] {
            do {
                _ = try await reader.terminal(id: id, on: link.hostId)
                XCTFail("Accepted \(id)")
            } catch MacUsageReader.Failure.invalidReport {}
        }
        XCTAssertEqual(try commands(), [])
    }

    func testNeverOpenAnotherHostThreadOrReplacementTerminal() async throws {
        for response in [metadata(id: "term_other"), metadata(host: "host_other"), metadata(thread: "thr_other"),
                         metadata(thread: "--help"), metadata(time: 124), metadata(status: "exited"), "{}"] {
            try fixture(response)
            do {
                try await reader.openThread(for: link)
                XCTFail("Opened \(response)")
            } catch {}
            XCTAssertEqual(try commands(), ["terminal show term_one --json"])
        }
    }

    func testNoClientOrWrongReceiptDoesNotClaimSuccess() async throws {
        for receipt in [#"{"threadId":"thr_work","delivered":0}"#, #"{"threadId":"thr_wrong","delivered":1}"#] {
            try fixture(metadata(), receipt: receipt)
            do {
                try await reader.openThread(for: link)
                XCTFail("Accepted \(receipt)")
            } catch MacUsageReader.Failure.unavailable {}
        }
    }

    func testStandbyFollowsOnlyTheVerifiedPeerAfterExit() async throws {
        let primary = try terminal(metadata())
        let standby = try terminal(metadata(id: "term_backup", time: 456))
        let unrelated = try terminal(metadata(id: "term_other"))
        let pair = try MacSessionPair(primary: primary, standby: standby)
        let both = try pair.select(from: [standby, unrelated, primary])
        XCTAssertEqual(both.terminal.link, primary.link)
        XCTAssertTrue(both.standbyRunning)
        XCTAssertFalse(try pair.select(from: [primary]).standbyRunning)
        XCTAssertEqual(try pair.select(from: [try terminal(metadata(status: "exited")), standby]).terminal.link, standby.link)
        XCTAssertThrowsError(try pair.select(from: [unrelated]))
        XCTAssertThrowsError(try pair.select(from: [try terminal(metadata(status: "disconnected")), standby]))
        XCTAssertThrowsError(try pair.select(from: [primary, standby, standby]))

        let listing = #"{"sessions":[\#(metadata(id: "term_backup", time: 456))]}"#
        try fixture(listing)
        let selection = try await reader.selection(for: pair)
        XCTAssertEqual(selection.terminal.link, standby.link)
        XCTAssertEqual(try commands(), ["terminal list --thread thr_work --json"])
    }

    func testStandbyRejectsChangesInIdentityOrProject() throws {
        let first = try terminal(metadata())
        let second = try terminal(metadata(id: "term_backup"))
        let pair = try MacSessionPair(primary: first, standby: second)
        XCTAssertThrowsError(try MacSessionPair(primary: first, standby: first))
        for row in [metadata(host: "host_other"), metadata(thread: "thr_other"), metadata(environment: "env_new"),
                    metadata(cwd: "/elsewhere"), metadata(status: "exited")] {
            XCTAssertThrowsError(try MacSessionPair(primary: terminal(row), standby: second))
        }
        for row in [metadata(host: "host_other"), metadata(thread: "thr_other"), metadata(environment: "env_new"),
                    metadata(time: 124)] {
            XCTAssertThrowsError(try pair.select(from: [terminal(row), second]))
        }
        XCTAssertThrowsError(try pair.select(from: [terminal(metadata(id: "term_backup", time: 222))]))
    }

    func testRelinkingOrForgettingClearsStandbyAndStoresNoPaths() throws {
        let domain = "PairTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: domain))
        defer { defaults.removePersistentDomain(forName: domain) }
        let pair = try MacSessionPair(primary: terminal(metadata()), standby: terminal(metadata(id: "term_backup")))
        pair.save(in: defaults)
        XCTAssertEqual(MacSessionPair.saved(for: link, in: defaults), pair)
        let encoded = try XCTUnwrap(defaults.data(forKey: "bbStandby.host_desk"))
        XCTAssertFalse(String(decoding: encoded, as: UTF8.self).contains("private-project"))
        link.save(in: defaults)
        XCTAssertNil(MacSessionPair.saved(for: link, in: defaults))
        pair.save(in: defaults)
        MacSessionLink.forget(host: "host_desk", in: defaults)
        XCTAssertNil(MacSessionPair.saved(for: link, in: defaults))
    }

    private func terminal(_ response: String) throws -> MacSessionLink.Terminal {
        try JSONDecoder().decode(MacSessionLink.Terminal.self, from: Data(response.utf8))
    }

    private func metadata(id: String = "term_one", host: String = "host_desk", thread: String = "thr_work",
                          time: Int = 123, status: String = "running",
                          environment: String = "env_work", cwd: String = "/private-project") -> String {
        #"""
        {"id":"\#(id)","hostId":"\#(host)","threadId":"\#(thread)","createdAt":\#(time),
         "status":"\#(status)","title":"Remote \nClaude","environmentId":"\#(environment)","initialCwd":"\#(cwd)"}
        """#
    }

    /// A real child process with no bb connection, terminal or provider.
    private func fixture(_ metadata: String, receipt: String = #"{"threadId":"thr_work","delivered":1}"#) throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let script = #"""
        #!/bin/sh
        cd "$(dirname "$0")" || exit 1
        echo "$*" >> calls
        case "$*" in
            'terminal show term_one --json') cat metadata ;;
            'terminal list --thread thr_work --json') cat metadata ;;
            'thread open thr_work --json') cat receipt ;;
            *) exit 2 ;;
        esac
        """#
        try script.write(to: reader.executable, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: reader.executable.path)
        for (name, value) in [("metadata", metadata), ("receipt", receipt), ("calls", "")] {
            try value.write(to: directory.appendingPathComponent(name), atomically: true, encoding: .utf8)
        }
    }

    private func commands() throws -> [String] {
        try String(contentsOf: directory.appendingPathComponent("calls"), encoding: .utf8)
            .split(separator: "\n").map(String.init)
    }
}
