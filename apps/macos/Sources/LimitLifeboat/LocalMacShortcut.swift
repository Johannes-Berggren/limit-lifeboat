import AppKit
import CryptoKit
import LimitLifeboatCore

/// A local, explicitly pinned Terminal shortcut for one remote membership.
/// The report supplies no executable, path, arguments, environment or command.
struct LocalMacShortcut: Equatable {
    let url: URL
    private let digest: String

    static func resolve(
        host: String, account: MacUsageReport.Account,
        defaults: UserDefaults = .standard,
        support: URL = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support", isDirectory: true)
            .appendingPathComponent(ApplicationVariant.current.applicationSupportDirectoryName, isDirectory: true)
    ) -> Self? {
        guard account.provider == "claude", MacSessionLink.validID(host, prefix: "host_"),
              let id = UUID(uuidString: account.id), id.uuidString == account.id.uppercased(),
              let pin = defaults.string(forKey: "bbLocalShortcut.\(host).\(id.uuidString)"),
              pin.utf8.count == 64 else { return nil }
        let root = support.appendingPathComponent("Local Shortcuts", isDirectory: true)
        let folder = root.appendingPathComponent(host, isDirectory: true)
        let url = folder.appendingPathComponent(id.uuidString + ".command")
        guard privateDirectory(root), privateDirectory(folder),
              let attributes = try? FileManager.default.attributesOfItem(atPath: url.path),
              attributes[.type] as? FileAttributeType == .typeRegular,
              attributes[.ownerAccountID] as? UInt32 == getuid(),
              attributes[.posixPermissions] as? Int == 0o700,
              attributes[.referenceCount] as? Int == 1,
              let size = attributes[.size] as? Int, (1...65536).contains(size),
              let script = try? Data(contentsOf: url),
              SHA256.hash(data: script).map({ String(format: "%02x", $0) }).joined() == pin else { return nil }
        return Self(url: url, digest: pin)
    }

    private static func privateDirectory(_ url: URL) -> Bool {
        guard let attributes = try? FileManager.default.attributesOfItem(atPath: url.path) else { return false }
        return attributes[.type] as? FileAttributeType == .typeDirectory
            && attributes[.ownerAccountID] as? UInt32 == getuid()
            && attributes[.posixPermissions] as? Int == 0o700
    }

    @MainActor
    func open(host: String, account: MacUsageReport.Account) async throws {
        // Recheck on click. A replacement must be explicitly pinned again.
        guard Self.resolve(host: host, account: account) == self else {
            throw CocoaError(.fileReadNoPermission)
        }
        let terminal = URL(fileURLWithPath: "/System/Applications/Utilities/Terminal.app")
        _ = try await NSWorkspace.shared.open(
            [url], withApplicationAt: terminal, configuration: NSWorkspace.OpenConfiguration()
        )
    }
}
