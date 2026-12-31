import XCTest
@testable import LimitLifeboat

final class LocalClaudeLoginTests: XCTestCase {
    private let address = "work+team@example.com"
    private let help = Data("  --email <email>  Fill in the email address\n".utf8)

    func testUntrustedAndMissingAddressesFallBackToRegularLogin() {
        let invalid: [String?] = [nil, "", "User", "--help@example.com", "one@a@b.org", "a@example.org\n",
                                  "a'@example.org", "a$HOME@example.org", "a;id@example.org", "a\\b@example.org",
                                  "a b@example.org", "$(whoami)@example.org", String(repeating: "x", count: 255) + "@example.com"]
        for address in invalid {
            let login = LocalClaudeLogin(email: address)
            XCTAssertNil(login.prefilledCommand)
            XCTAssertEqual(login.arguments(help: help), ["auth", "login"])
        }
    }

    func testStandaloneLoginRequiresExactOptionAndKeepsAddressOneArgument() {
        let hint = LocalClaudeLogin(email: address)
        XCTAssertEqual(hint.arguments(help: help), ["auth", "login", "--email", address])
        for missing in [nil, Data(), Data("--email-verify <value>".utf8)] {
            XCTAssertEqual(hint.arguments(help: missing), ["auth", "login"])
        }
    }

    func testMembershipGuidanceIsOnlyDisplayText() {
        let individual = LocalClaudeLogin.membershipNote(label: "Work", plan: "Max", organization: nil)
        let team = LocalClaudeLogin.membershipNote(label: "Work", plan: "Team", organization: "Org\n\u{1b}")
        XCTAssertEqual(individual, "Work · Max")
        XCTAssertEqual(team, "Work · Team · Org")
        XCTAssertEqual(LocalClaudeLogin.membershipNote(label: "Work", plan: "", organization: nil), "Work")
    }

    @MainActor
    func testPrivateFileRemovesItselfAndUsesOnlySupportedOptions() async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("CLI's $(echo unexpected) \(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let cli = root.appendingPathComponent("claude")
        let fake = #"""
        #!/bin/sh
        test ! -e "$SCRIPT" || exit 7
        if [ "$3" = "--help" ]; then echo "$AVAILABLE"; exit 0; fi
        printf '%s\n' "$@"
        """#
        try fake.write(to: cli, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: cli.path)
        let launcher = TerminalCommandLauncher()
        let prefix = TerminalCommandLauncher.loginPathExport(executablePath: cli.path)
        let hint = LocalClaudeLogin(email: address)
        for option in ["--email <email>", "--email-verify", ""] {
            let script = try launcher.prepareCommandFile(prefix + XCTUnwrap(hint.prefilledCommand))
            defer { try? FileManager.default.removeItem(at: script) }
            let attributes = try FileManager.default.attributesOfItem(atPath: script.path)
            XCTAssertEqual(attributes[.posixPermissions] as? Int, 0o700)
            let process = Process()
            process.executableURL = script
            process.environment = ["SCRIPT": script.path, "AVAILABLE": option,
                                   "PATH": "/bin:/usr/bin", "HOME": root.path, "ZDOTDIR": root.path]
            let pipe = Pipe()
            process.standardOutput = pipe
            process.standardInput = FileHandle.nullDevice
            try process.run()
            let output = pipe.fileHandleForReading.readDataToEndOfFile()
            process.waitUntilExit()
            XCTAssertEqual(process.terminationStatus, 0)
            XCTAssertFalse(FileManager.default.fileExists(atPath: script.path))
            let args = String(decoding: output, as: UTF8.self).split(separator: "\n").map(String.init)
            XCTAssertEqual(args, hint.arguments(help: Data(option.utf8)))
        }
    }

    @MainActor
    func testLoginPathIgnoresUnusableLocations() async {
        let plain = TerminalCommandLauncher.loginPathExport(executablePath: nil)
        for path in ["relative/tool", "/tmp/one:two/claude", "/tmp/new\nline/claude"] {
            XCTAssertEqual(TerminalCommandLauncher.loginPathExport(executablePath: path), plain)
        }
    }
}
