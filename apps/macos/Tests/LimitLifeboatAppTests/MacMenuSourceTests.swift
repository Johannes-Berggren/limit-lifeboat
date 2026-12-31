import XCTest
@testable import LimitLifeboat

@MainActor
final class MacMenuSourceTests: XCTestCase {
    private let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    private let domain = "MacMenuTests.\(UUID().uuidString)"
    private var defaults: UserDefaults { UserDefaults(suiteName: domain)! }
    private var reader: MacUsageReader { MacUsageReader(executable: directory.appendingPathComponent("bb")) }
    private var connections: MacMenuConnections { MacMenuConnections(home: directory) }

    private func source() -> MacMenuSource {
        let cli = reader
        return MacMenuSource(defaults: defaults, connections: connections, installed: { cli })
    }

    func testStartsLocalAndRestoresOnlyExplicitSelection() async throws {
        try fixture()
        defer { cleanup() }
        let model = source()
        XCTAssertFalse(model.remote)
        XCTAssertFalse(model.hasPinnedMac)
        XCTAssertEqual(try commands(), [])
        model.showRemote()
        try await waitUntil { model.state == .choose }
        XCTAssertEqual(try commands(), ["machine list --json"])
        model.select("--help")
        XCTAssertNil(model.machine)
        model.select("host_office")
        try await waitUntil { model.state == .ready }
        XCTAssertEqual(model.report?.status.accounts.count, 1)
        XCTAssertEqual(try commands(), ["machine list --json", "lifeboat status --host host_office --json"])
        let stored = try XCTUnwrap(defaults.persistentDomain(forName: domain))
        XCTAssertEqual(Set(stored.keys), ["bbMenuHost", "bbMenuRemote"])
        let restored = source()
        XCTAssertTrue(restored.remote)
        try await waitUntil { restored.state == .ready }
        XCTAssertEqual(restored.machine?.id, "host_office")
        restored.showLocal()
        XCTAssertTrue(restored.hasPinnedMac)
        XCTAssertNil(restored.report)
        XCTAssertNil(restored.machine)
        XCTAssertFalse(source().remote)
        model.showLocal()
    }

    func testOldResponseCannotReplaceAnotherMacOrLocalMode() async throws {
        try fixture()
        defer { cleanup() }
        let model = source()
        model.showRemote()
        try await waitUntil { model.state == .choose }
        model.select("host_slow")
        try await waitUntil { (try? self.commands().last)?.contains("host_slow") == true }
        model.select("host_office")
        XCTAssertNil(model.report)
        try await waitUntil { model.state == .ready }
        try await waitUntil { self.exists("finished") }
        XCTAssertEqual(model.report?.host, "Office")
        try FileManager.default.removeItem(at: directory.appendingPathComponent("finished"))
        model.select("host_slow")
        try await waitUntil { (try? self.commands().last)?.contains("host_slow") == true }
        model.showLocal()
        try await waitUntil { self.exists("finished") }
        XCTAssertNil(model.report)
        XCTAssertFalse(model.remote)
    }

    func testConnectionIsExplicitAndCannotUseAPathFromDefaults() async throws {
        try fixture()
        defer { cleanup() }
        let local = directory.appendingPathComponent(".bb-machines/work")
        let cli = local.appendingPathComponent("npm/bin/bb")
        try FileManager.default.createDirectory(at: cli.deletingLastPathComponent(), withIntermediateDirectories: true)
        try FileManager.default.copyItem(at: reader.executable, to: cli)
        try FileManager.default.createSymbolicLink(at: directory.appendingPathComponent(".bb-machines/link"), withDestinationURL: local)
        XCTAssertEqual(Array(connections.directories().keys), ["work"])
        defaults.set("../other", forKey: "bbMenuConnection")
        defaults.set("host_office", forKey: "bbMenuHost")
        defaults.set(true, forKey: "bbMenuRemote")
        let model = source()
        try await waitUntil { model.state == .unavailable }
        XCTAssertTrue(model.remote)
        XCTAssertEqual(try commands(), [])
        model.changeConnection("work")
        try await waitUntil { model.state == .choose }
        XCTAssertNil(model.machine)
        XCTAssertNil(defaults.string(forKey: "bbMenuHost"))
        model.select("host_office")
        try await waitUntil { model.state == .ready }
        let recorded = try String(contentsOf: directory.appendingPathComponent("connection"), encoding: .utf8)
        XCTAssertEqual(URL(fileURLWithPath: recorded).resolvingSymlinksInPath().path,
                       local.resolvingSymlinksInPath().path)
        model.showLocal()
    }

    func testUnreachableAndMissingSourcesNeverFallBackToLocal() async throws {
        try fixture()
        defer { cleanup() }
        defaults.set(true, forKey: "bbMenuRemote")
        defaults.set("host_missing", forKey: "bbMenuHost")
        let model = source()
        try await waitUntil { model.state == .unavailable }
        XCTAssertNil(model.machine)
        XCTAssertTrue(model.remote)
        model.select("host_office")
        try await waitUntil { model.state == .ready }
        try Data().write(to: directory.appendingPathComponent("offline"))
        model.reload()
        XCTAssertNil(model.report)
        try await waitUntil { model.state == .failed }
        XCTAssertNil(model.report)
        XCTAssertEqual(model.machine?.id, "host_office")
        XCTAssertTrue(model.remote)
        model.showLocal()
    }

    private func waitUntil(_ done: () -> Bool) async throws {
        let clock = ContinuousClock()
        let end = clock.now.advanced(by: .seconds(8))
        while !done() {
            guard clock.now < end else { throw CocoaError(.executableLoad) }
            try await Task.sleep(for: .milliseconds(20))
        }
    }

    private func exists(_ name: String) -> Bool {
        FileManager.default.fileExists(atPath: directory.appendingPathComponent(name).path)
    }

    private func commands() throws -> [String] {
        try String(contentsOf: directory.appendingPathComponent("commands"), encoding: .utf8)
            .split(separator: "\n").map(String.init)
    }

    private func cleanup() {
        defaults.removePersistentDomain(forName: domain)
        try? FileManager.default.removeItem(at: directory)
    }

    private func fixture() throws {
        let script = #"""
        #!/bin/sh
        cd "$(dirname "$0")" || exit 1
        echo "$*" >> commands
        case "$*" in
          'machine list --json')
            echo '[{"id":"host_office","name":"Office","os":{"family":"macos"}},{"id":"host_slow","name":"Slow","os":{"family":"macos"}}]'
            exit 0 ;;
          'lifeboat status --host host_office --json') name=Office ;;
          'lifeboat status --host host_slow --json') name=Slow; sleep 0.4; touch finished ;;
          *) exit 2 ;;
        esac
        test ! -f offline || exit 3
        case "$BB_DATA_DIR" in */work) printf '%s' "$BB_DATA_DIR" > connection ;; esac
        now=$(date -u +%FT%TZ)
        echo "{\"host\":\"$name\",\"status\":{\"schema\":2,\"generatedAt\":\"$now\",\"app\":{\"running\":true},\"accounts\":[{\"id\":\"one\",\"label\":\"Work\",\"isActive\":true,\"provider\":\"claude\",\"issues\":[]}]}}"
        """#
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try script.write(to: reader.executable, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: reader.executable.path)
        try Data().write(to: directory.appendingPathComponent("commands"))
    }
}
