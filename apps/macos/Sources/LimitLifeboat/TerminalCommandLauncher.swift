import AppKit
import Foundation

/// Owns the macOS-specific mechanics for opening Terminal and launching a
/// command. Login workflow decisions remain in `AppState`; Apple Events and
/// temporary command-file fallback no longer do.
@MainActor
final class TerminalCommandLauncher {
    private let workspace: NSWorkspace
    private let fileManager: FileManager
    private let terminalURL = URL(fileURLWithPath: "/System/Applications/Utilities/Terminal.app")

    init(workspace: NSWorkspace = .shared, fileManager: FileManager = .default) {
        self.workspace = workspace
        self.fileManager = fileManager
    }

    func open() {
        workspace.openApplication(at: terminalURL, configuration: NSWorkspace.OpenConfiguration())
    }

    /// Let Terminal find the CLI resolved by the app, including paths with
    /// spaces or shell metacharacters. Only the fixed suffix expands variables.
    static func loginPathExport(executablePath: String?) -> String {
        let suffix = #""$HOME/.npm-global/bin:/opt/homebrew/bin:/usr/local/bin:$PATH"; "#
        guard let path = executablePath, path.hasPrefix("/"), !path.contains(":"),
              path.rangeOfCharacter(from: .controlCharacters.union(.newlines)) == nil else {
            return "export PATH=" + suffix
        }
        let directory = (path as NSString).deletingLastPathComponent
        let quoted = directory.replacingOccurrences(of: "'", with: "'\\''")
        return "export PATH='\(quoted)':" + suffix
    }

    /// Returns nil on success or a user-facing explanation on failure.
    ///
    /// Only pass a generic login command and a shell-quoted PATH. Never pass
    /// an account label or email here. Terminal can retain this in history.
    func runViaAutomation(_ command: String) -> String? {
        let escaped = command
            .replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\"", with: "\\\"")
        let scriptSource = """
        tell application "Terminal"
            do script "\(escaped)"
            activate
        end tell
        """

        var errorInfo: NSDictionary?
        if NSAppleScript(source: scriptSource)?.executeAndReturnError(&errorInfo) != nil {
            return nil
        }
        let code = errorInfo?[NSAppleScript.errorNumber] as? Int
        if code == -1743 {
            return "Terminal automation is turned off for Limit Lifeboat. Enable it in System Settings → Privacy & Security → Automation to log in with one click."
        }
        if let message = errorInfo?[NSAppleScript.errorMessage] as? String, !message.isEmpty {
            return "Could not drive Terminal: \(message)"
        }
        return "Could not drive Terminal to run the login command."
    }

    /// Terminal executes the script by path. Remove it before starting the
    /// CLI, even if login is later cancelled or left waiting for the browser.
    func prepareCommandFile(_ command: String) throws -> URL {
        let scriptURL = fileManager.temporaryDirectory
            .appendingPathComponent("limit-lifeboat-login-\(UUID().uuidString).command")
        let contents = "#!/bin/zsh\n[[ \"$0\" == */limit-lifeboat-login-*.command ]] && /bin/rm -f -- \"$0\"\n\(command)\n"
        let descriptor = Darwin.open(scriptURL.path, O_CREAT | O_EXCL | O_WRONLY, 0o700)
        guard descriptor >= 0 else { throw CocoaError(.fileWriteUnknown) }
        let file = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
        do {
            try file.write(contentsOf: Data(contents.utf8))
            try file.close()
            return scriptURL
        } catch {
            try? fileManager.removeItem(at: scriptURL)
            throw error
        }
    }

    /// Automation-free launch for hinted logins and fallback for generic ones.
    func runViaCommandFile(_ command: String) -> Bool {
        guard let scriptURL = try? prepareCommandFile(command) else { return false }
        // Also expire an unopened file if Terminal refuses or never launches.
        DispatchQueue.main.asyncAfter(deadline: .now() + 120) {
            try? FileManager.default.removeItem(at: scriptURL)
        }

        let configuration = NSWorkspace.OpenConfiguration()
        configuration.activates = true
        workspace.open(
            [scriptURL],
            withApplicationAt: terminalURL,
            configuration: configuration,
            completionHandler: nil
        )
        return true
    }
}
