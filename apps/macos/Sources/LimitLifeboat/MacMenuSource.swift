import Foundation
import Combine
import LimitLifeboatCore

/// A bb machine enrollment lives outside the GUI app's default CLI context.
/// Only the local folder name is a preference. The bb CLI owns the connection.
struct MacMenuConnections {
    var home = FileManager.default.homeDirectoryForCurrentUser

    func directories() -> [String: URL] {
        let folder = home.appendingPathComponent(".bb-machines", isDirectory: true)
        let entries = (try? FileManager.default.contentsOfDirectory(
            at: folder, includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey],
            options: .skipsHiddenFiles
        )) ?? []
        var result: [String: URL] = [:]
        for entry in entries {
            guard let properties = try? entry.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey]),
                  properties.isDirectory == true, properties.isSymbolicLink == false,
                  entry.lastPathComponent.rangeOfCharacter(from: .controlCharacters) == nil,
                  FileManager.default.isExecutableFile(atPath: entry.appendingPathComponent("npm/bin/bb").path)
            else { continue }
            result[entry.lastPathComponent] = entry
        }
        return result
    }
}

/// A separate display model. A remote row can never enter local account
/// storage, eligibility, switching, automatic recovery or notification logic.
@MainActor
final class MacMenuSource: ObservableObject {
    enum LoadState { case loading, choose, unavailable, reading, failed, ready }

    @Published private(set) var remote = false
    @Published private(set) var state: LoadState = .choose
    @Published private(set) var machines: [UsageMac] = []
    @Published private(set) var machine: UsageMac?
    @Published private(set) var reader: MacUsageReader?
    @Published private(set) var report: MacUsageReport?
    @Published private(set) var connection: String
    @Published private(set) var choices: [String] = []
    @Published private(set) var revision = 0

    private let defaults: UserDefaults
    private let connections: MacMenuConnections
    private let installed: () -> MacUsageReader?
    private var task: Task<Void, Never>?

    init(defaults: UserDefaults = .standard, connections: MacMenuConnections = .init(),
         installed: @escaping () -> MacUsageReader? = { MacUsageReader.installed }) {
        self.defaults = defaults
        self.connections = connections
        self.installed = installed
        connection = defaults.string(forKey: "bbMenuConnection") ?? ""
        if defaults.bool(forKey: "bbMenuRemote") {
            showRemote()
        }
    }

    deinit { task?.cancel() }

    var hasPinnedMac: Bool { defaults.string(forKey: "bbMenuHost") != nil }

    func showLocal() {
        task?.cancel()
        task = nil
        remote = false
        defaults.set(false, forKey: "bbMenuRemote")
        report = nil
        machine = nil
        reader = nil
        machines = []
    }

    func showRemote() {
        remote = true
        reload()
    }

    func changeConnection(_ name: String) {
        guard remote, name != connection, name.isEmpty || choices.contains(name) else { return }
        connection = name
        defaults.set(name, forKey: "bbMenuConnection")
        defaults.removeObject(forKey: "bbMenuHost")
        defaults.set(false, forKey: "bbMenuRemote")
        reload()
    }

    func select(_ id: String) {
        guard remote, let selected = machines.first(where: { $0.id == id }), let reader else { return }
        defaults.set(selected.id, forKey: "bbMenuHost")
        defaults.set(true, forKey: "bbMenuRemote")
        task?.cancel()
        revision += 1
        machine = selected
        report = nil
        state = .reading
        task = Task { [weak self] in
            while !Task.isCancelled {
                do {
                    let result = try await reader.report(for: selected)
                    guard !Task.isCancelled else { return }
                    self?.report = result
                    self?.state = .ready
                } catch {
                    guard !Task.isCancelled else { return }
                    self?.report = nil
                    self?.state = .failed
                }
                try? await Task.sleep(for: .seconds(60))
            }
        }
    }

    func reload() {
        guard remote else { return }
        task?.cancel()
        revision += 1
        report = nil
        machine = nil
        machines = []
        reader = nil
        let directories = connections.directories()
        choices = directories.keys.sorted()
        let wanted = defaults.string(forKey: "bbMenuHost")
        state = .loading
        task = Task { [weak self, installed, connection] in
            while !Task.isCancelled {
                if var reader = installed(), connection.isEmpty || directories[connection] != nil {
                    reader.dataDirectory = directories[connection]
                    if let list = try? await reader.machines() {
                        guard !Task.isCancelled else { return }
                        self?.reader = reader
                        self?.machines = list
                        if let wanted, list.contains(where: { $0.id == wanted }) {
                            self?.select(wanted)
                            return
                        }
                        self?.state = wanted == nil ? .choose : .unavailable
                        if wanted == nil { return }
                    } else if !Task.isCancelled {
                        self?.state = .unavailable
                    }
                } else {
                    self?.state = .unavailable
                    return
                }
                try? await Task.sleep(for: .seconds(60))
            }
        }
    }
}

extension MacUsageReport {
    /// Both the popover and the menu extra use the same filtered windows.
    /// Never substitute a local quota when a source or login is unavailable.
    func menuSummary(now: Date) -> MenuBarSummary {
        guard isCurrent(at: now), status.app.running else { return .empty }
        let groups: [MenuBarProviderLimits] = Provider.allCases.compactMap { provider in
            let active = status.accounts.filter { $0.provider == provider.rawValue && $0.isActive }
            guard let account = active.first else { return nil }
            guard active.count == 1, case .limits(let windows) = account.display(now: now) else {
                return MenuBarProviderLimits(provider: provider, limits: [])
            }
            let limits = windows.map { window in
                MenuBarLimitValue(
                    label: window.menuLabel, usedPercent: window.usedPercent,
                    riskLevel: UsageThresholds.standard.riskLevel(usedPercent: Double(window.usedPercent))
                )
            }
            return MenuBarProviderLimits(provider: provider, limits: limits)
        }
        guard !groups.isEmpty else { return .empty }
        let detail = groups.map { group in
            let values = group.limits.map { "\($0.label) \($0.leftPercent)% left" }
            return group.provider.displayName + " " + (values.isEmpty ? "unavailable" : values.joined(separator: ", "))
        }
        return MenuBarSummary(
            claudeValue: "–", codexValue: "–", accessibilityText: detail.joined(separator: ". "),
            riskLevel: groups.flatMap(\.limits).map(\.riskLevel).min() ?? .unknown,
            activeProviderLimits: groups
        )
    }
}

private extension MacUsageReport.Limit {
    var menuLabel: String {
        switch kind {
        case "session": return "S"
        case "weekly": return "W"
        case "weeklyScoped":
            if let scope = label.split(separator: "(").dropFirst().first?.first, scope.isLetter {
                return String(scope)
            }
            return "W"
        default: return label.first.flatMap { $0.isLetter ? String($0) : nil } ?? "•"
        }
    }
}
