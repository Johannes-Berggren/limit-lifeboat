import Foundation

/// Interactive shortcut for local files on a Mac with the installed app.
/// Runs outside bb, has no remote mode and never reads a credential store.
@main
enum ClaudeLoginMain {
    struct Report: Decodable {
        struct Account: Decodable {
            struct Issue: Decodable { let code: String }
            let provider: String
            let label: String
            let plan: String?
            let organization: String?
            let email: String?
            let isActive: Bool
            let issues: [Issue]

            var title: String {
                LocalClaudeLogin.membershipNote(label: label, plan: plan, organization: organization)
            }
        }
        let schema: Int
        let accounts: [Account]
    }

    static func fail(_ message: String) -> Never {
        FileHandle.standardError.write(Data((message + "\n").utf8))
        exit(1)
    }

    private static func output(_ executable: String, _ arguments: [String]) throws -> Data {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = arguments
        process.standardInput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        let pipe = Pipe()
        process.standardOutput = pipe
        try process.run()
        let result = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else { throw CocoaError(.executableLoad) }
        return result
    }

    static func main() {
        let args = Array(CommandLine.arguments.dropFirst())
        let listOnly = args == ["--list"]
        guard args.isEmpty || listOnly else { fail("Usage: lifeboat-login [--list]") }
        guard listOnly || (isatty(STDIN_FILENO) == 1 && isatty(STDOUT_FILENO) == 1) else {
            fail("Run lifeboat-login in an interactive local terminal or use --list.")
        }
        let cli = "/Applications/Limit Lifeboat.app/Contents/Helpers/limit-lifeboat"
        let requirement = #"identifier "com.limitlifeboat.app.cli" and anchor apple generic and certificate leaf[subject.OU] = "\#(DistributionIdentity.appleTeamIdentifier)""#
        guard (try? output("/usr/bin/codesign", ["--verify", "--strict", "-R=" + requirement, cli])) != nil,
              let data = try? output(cli, ["list", "--json", "--detail"]),
              let report = try? JSONDecoder().decode(Report.self, from: data), report.schema == 2 else {
            fail("Couldn’t verify or read the installed Limit Lifeboat CLI in /Applications.")
        }
        let accounts = report.accounts.filter { $0.provider == "claude" }
        guard !accounts.isEmpty else { fail("Add a Claude account in Limit Lifeboat on this Mac first.") }
        for (index, account) in accounts.enumerated() {
            let active = account.isActive ? " · CLI default" : ""
            let issue = account.issues.contains { $0.code == "needs_login" } ? " · Sign in again" : ""
            print("\(index + 1). \(account.title)\(active)\(issue)")
        }
        guard !listOnly else { return }
        let overrides = ["CLAUDE_CONFIG_DIR", "CLAUDE_SECURESTORAGE_CONFIG_DIR", "CLAUDE_CODE_CUSTOM_OAUTH_URL",
                         "CLAUDE_CODE_OAUTH_TOKEN", "ANTHROPIC_AUTH_TOKEN", "ANTHROPIC_API_KEY", "ANTHROPIC_BASE_URL"]
        guard overrides.allSatisfy({ (ProcessInfo.processInfo.environment[$0] ?? "").isEmpty }) else {
            fail("Use a local shell with Claude’s default configuration and no authentication overrides.")
        }
        let home = FileManager.default.homeDirectoryForCurrentUser
        let paths = [home.appendingPathComponent(".local/bin/claude").path, "/opt/homebrew/bin/claude", "/usr/local/bin/claude"]
        guard let claude = paths.first(where: FileManager.default.isExecutableFile(atPath:)) else {
            fail("Install Claude Code on this Mac first.")
        }
        print("\nSigning in sets the default for new Claude sessions on this Mac.")
        print("To keep your current default, use the account’s Log In via Terminal menu in Limit Lifeboat.")
        print("Choose a number or press Return to cancel: ", terminator: "")
        fflush(stdout)
        guard let answer = readLine(), !answer.isEmpty else { return }
        guard let choice = Int(answer), (1...accounts.count).contains(choice) else {
            fail("Invalid choice. No login started.")
        }
        let account = accounts[choice - 1]
        print("Check the membership in Claude before approving — \(account.title)")
        let hint = LocalClaudeLogin(email: account.email)
        let help = try? output(claude, ["auth", "login", "--help"])
        // A Process child can be in a background process group and stop at
        // the first interactive prompt. Replace this helper to keep Claude
        // in the foreground with the original terminal and signal handling.
        let arguments = [claude] + hint.arguments(help: help)
        var argv = arguments.map { strdup($0) }
        guard !argv.contains(where: { $0 == nil }) else { fail("Couldn’t prepare the login.") }
        argv.append(nil)
        fflush(stdout)
        execv(claude, &argv)
        fail("Couldn’t start Claude Code. Use Log In on the account in Limit Lifeboat.")
    }
}
