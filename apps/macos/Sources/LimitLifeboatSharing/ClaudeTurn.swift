import Darwin
import Foundation
import Security

/// Launch only the signed native binary. Neither a shell nor PATH resolution
/// should ever see the selected token. Each turn gets a new, empty home.
package struct ClaudeTurn {
    fileprivate static let setupTokenPrefix = "sk-ant-oat01-"

    // Format is only a guard against pasting an unrelated secret. Even
    // 'claude auth status' accepts a made-up token without contacting anyone.
    package static func isPlausible(_ token: String) -> Bool {
        return token.hasPrefix(setupTokenPrefix) && token.utf8.count > setupTokenPrefix.utf8.count
            && token.utf8.count < 4095
            && token.utf8.allSatisfy { (33...126).contains($0) }
    }

    package enum Mode { case live, fixture(UInt16) }
    package enum Failure: Error { case conflict, invalidBinary, invalidInput, unavailable, rejected }

    private let binary: URL
    package let mode: Mode

    package init(binary: String, mode: Mode, environment: [String: String] = ProcessInfo.processInfo.environment) throws {
        try Self.checkConflicts(environment)
        guard binary.hasPrefix("/") else { throw Failure.invalidBinary }
        self.binary = URL(fileURLWithPath: binary).resolvingSymlinksInPath()
        self.mode = mode
        try verifyBinary()
    }

    package static func checkConflicts(_ environment: [String: String]) throws {
        let prefixes = ["ANTHROPIC_", "CLAUDE_CODE_OAUTH_", "CLAUDE_CODE_USE_", "CLAUDE_CODE_API_KEY"]
        guard !environment.keys.contains(where: { key in prefixes.contains(where: key.hasPrefix) }) else {
            throw Failure.conflict
        }
    }

    private func verifyBinary() throws {
        let requirement = """
            identifier "com.anthropic.claude-code" and anchor apple generic
            and certificate 1[field.1.2.840.113635.100.6.2.6]
            and certificate leaf[field.1.2.840.113635.100.6.1.13]
            and certificate leaf[subject.OU] = Q6L2SF6YDW
            """
        var expected: SecRequirement?
        var code: SecStaticCode?
        guard SecRequirementCreateWithString(requirement as CFString, [], &expected) == errSecSuccess,
              let expected, SecStaticCodeCreateWithPath(binary as CFURL, [], &code) == errSecSuccess,
              let code, SecStaticCodeCheckValidity(code, SecCSFlags(rawValue: kSecCSStrictValidate), expected) == errSecSuccess
        else { throw Failure.invalidBinary }
    }

    package static func childEnvironment(home: URL, token: String, mode: Mode) throws -> [String: String] {
        guard Self.isPlausible(token) else { throw Failure.invalidInput }
        var values = [
            "HOME": home.path, "CFFIXED_USER_HOME": home.path, "TMPDIR": home.path,
            "PATH": "/usr/bin:/bin:/usr/sbin:/sbin",
            "CLAUDE_CONFIG_DIR": home.appendingPathComponent("config").path,
            "CLAUDE_CODE_DISABLE_NONESSENTIAL_TRAFFIC": "1", "DISABLE_AUTOUPDATER": "1",
            "CLAUDE_CODE_OAUTH_TOKEN": token
        ]
        if case let .fixture(port) = mode {
            // Even a miswired caller cannot route a real value to a test server.
            guard port > 0, SyntheticToken.allCases.contains(where: { $0.value == token }) else {
                throw Failure.invalidInput
            }
            values["ANTHROPIC_BASE_URL"] = "http://127.0.0.1:\(port)"
        }
        return values
    }

    package static let arguments = [
        "-p", "--model", "haiku", "--max-turns", "1", "--no-session-persistence",
        "--tools", "", "--strict-mcp-config", "--disable-slash-commands", "--setting-sources", "", "--safe-mode",
        "--output-format", "json"
    ]

    package func run(token: String, prompt: String) throws -> String {
        guard !prompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, prompt.utf8.count <= 2048,
              !prompt.contains("sk-ant-") else { throw Failure.invalidInput }
        if case .fixture = mode, prompt != "fixture" { throw Failure.invalidInput }

        let files = FileManager.default
        var path = Array(files.temporaryDirectory.appendingPathComponent("lifeboat-turn.XXXXXX").path.utf8CString)
        guard mkdtemp(&path) != nil else { throw Failure.unavailable }
        let home = URL(fileURLWithPath: String(cString: path), isDirectory: true)
        defer { try? files.removeItem(at: home) }
        let environment = try Self.childEnvironment(home: home, token: token, mode: mode)

        // This checks credential selection only. Even a fake token can pass
        // status. Only the prompt can establish whether inference works.
        let status = try invoke(["auth", "status", "--json"], home: home, environment: environment)
        try Self.checkSelection(status)
        let response = try invoke(Self.arguments, home: home, environment: environment, input: prompt)
        return try Self.answer(response)
    }

    package struct Output {
        package init(code: Int32, data: Data) {
            self.code = code
            self.data = data
        }
        let code: Int32
        let data: Data
    }

    package static func checkSelection(_ output: Output) throws {
        struct Status: Decodable {
            let loggedIn: Bool
            let authMethod: String
        }
        guard output.code == 0, let status = try? JSONDecoder().decode(Status.self, from: output.data),
              status.loggedIn, status.authMethod == "oauth_token" else { throw Failure.conflict }
    }

    package static func answer(_ output: Output) throws -> String {
        struct Result: Decodable {
            let type: String
            let is_error: Bool
            let api_error_status: Int?
            let result: String?
        }
        guard let value = try? JSONDecoder().decode(Result.self, from: output.data),
              value.type == "result" else { throw Failure.unavailable }
        if value.api_error_status == 401 { throw Failure.rejected }
        guard output.code == 0, !value.is_error, let text = value.result, !text.contains("sk-ant-") else {
            throw Failure.unavailable
        }
        return String(text.unicodeScalars.filter { $0 == "\n" || $0 == "\t" || !CharacterSet.controlCharacters.contains($0) })
    }

    private func invoke(
        _ arguments: [String], home: URL, environment: [String: String], input: String? = nil
    ) throws -> Output {
        let process = Process()
        process.executableURL = binary
        process.arguments = arguments
        process.currentDirectoryURL = home
        process.environment = environment
        let out = Pipe()
        let stdin = Pipe()
        process.standardInput = stdin
        process.standardOutput = out
        process.standardError = FileHandle.nullDevice
        try verifyBinary()
        try process.run()
        let timeout = DispatchWorkItem { [weak process] in
            if let process, process.isRunning { kill(process.processIdentifier, SIGKILL) }
        }
        DispatchQueue.global().asyncAfter(deadline: .now() + 90, execute: timeout)
        defer { timeout.cancel() }
        // Single bounded line. Do not put a prompt in process arguments.
        if let input {
            let writer = stdin.fileHandleForWriting
            _ = fcntl(writer.fileDescriptor, F_SETNOSIGPIPE, 1)
            try? writer.write(contentsOf: Data(input.utf8))
        }
        try? stdin.fileHandleForWriting.close()
        let data = out.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        guard process.terminationReason == .exit else { throw Failure.unavailable }
        return Output(code: process.terminationStatus, data: data)
    }
}

package enum SyntheticToken: String, CaseIterable {
    case personal, team, refused

    // Reserve the whole fixture namespace even for samples no longer listed.
    static let prefix = ClaudeTurn.setupTokenPrefix + "fixture-"
    package var value: String { Self.prefix + rawValue }
}
