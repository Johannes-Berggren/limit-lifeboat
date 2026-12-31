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
        MacUsageWindow.shared.show(
            reader: MacUsageReader(executable: cli),
            initialHost: CommandLine.arguments.dropFirst().first
        )
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }
}
