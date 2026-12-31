import AppKit

/// Standalone entry point for bb terminals whose connection is scoped to
/// that terminal. No second menu bar item or app credential services.
@main
@MainActor
final class MacUsageMain: NSObject, NSApplicationDelegate {
    static func main() {
        let app = NSApplication.shared
        let delegate = MacUsageMain()
        app.delegate = delegate
        app.setActivationPolicy(.regular)
        withExtendedLifetime(delegate) { app.run() }
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        // Only this explicitly invoked terminal tool uses the caller’s PATH.
        // Finder launches of the regular app use fixed install locations.
        let path = ProcessInfo.processInfo.environment["PATH"] ?? ""
        let cli = path.split(separator: ":").filter { $0.hasPrefix("/") }
            .map { URL(fileURLWithPath: String($0)).appendingPathComponent("bb") }
            .first { FileManager.default.isExecutableFile(atPath: $0.path) }
        guard let cli else {
            FileHandle.standardError.write(Data("Open Mac usage in a connected bb terminal.\n".utf8))
            NSApp.terminate(nil)
            return
        }
        let arguments = Array(CommandLine.arguments.dropFirst())
        guard [0, 1, 3, 5].contains(arguments.count),
              arguments.first.map({ MacSessionLink.validID($0, prefix: "host_") }) ?? true,
              arguments.count < 3 || (arguments[1] == "--session" && MacSessionLink.validID(arguments[2], prefix: "term_")),
              arguments.count < 5 || (arguments[3] == "--standby" && MacSessionLink.validID(arguments[4], prefix: "term_"))
        else {
            FileHandle.standardError.write(Data("Usage: lifeboat-macs [host_ID [--session term_ID [--standby term_ID]]]\n".utf8))
            exit(2)
        }
        MacUsageWindow.shared.show(
            reader: MacUsageReader(executable: cli),
            initialHost: arguments.first,
            initialTerminal: arguments.count >= 3 ? arguments[2] : nil,
            initialStandby: arguments.count == 5 ? arguments[4] : nil
        )
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }
}
