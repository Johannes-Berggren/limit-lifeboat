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

    private func metadata(id: String = "term_one", host: String = "host_desk", thread: String = "thr_work",
                          time: Int = 123, status: String = "running") -> String {
        #"""
        {"id":"\#(id)","hostId":"\#(host)","threadId":"\#(thread)","createdAt":\#(time),
         "status":"\#(status)","title":"Remote \nClaude","initialCwd":"never saved"}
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
