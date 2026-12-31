import Foundation

/// A display-only subset of bb's Lifeboat status. No provider stores, command
/// socket, session inventory or local account model are involved in this view.
struct MacUsageReport: Decodable {
    struct Status: Decodable {
        struct App: Decodable { let running: Bool }
        let schema: Int
        let generatedAt: Date
        let app: App
        let accounts: [Account]
    }

    struct Account: Decodable, Identifiable {
        struct Issue: Decodable {
            let code: String
            let severity: String
        }

        let id: String
        let provider: String
        let label: String
        let email: String?
        let plan: String?
        let isActive: Bool
        let issues: [Issue]
        let reading: Reading?

        enum Display: Equatable {
            case unavailable(String)
            case limits([Limit])
        }

        func display(now: Date) -> Display {
            if issues.contains(where: { $0.code == "needs_login" }) {
                return .unavailable("Sign-in required on the selected Mac")
            }
            if issues.contains(where: { $0.severity != "info" && $0.code != "stale_reading" }) {
                return .unavailable("Needs attention")
            }
            guard let reading else { return .unavailable("No reading yet") }
            guard reading.risk != "stale", (0...1800).contains(reading.ageSeconds),
                  (-60...1800).contains(now.timeIntervalSince(reading.lastRefreshed)),
                  !issues.contains(where: { $0.code == "stale_reading" }) else {
                return .unavailable("Reading is old")
            }
            let limits = reading.windows.filter {
                (0...100).contains($0.usedPercent) && ($0.resetsAt ?? .distantFuture) > now
            }
            return limits.isEmpty ? .unavailable("Waiting for a new reading") : .limits(limits)
        }
    }

    struct Reading: Decodable {
        let risk: String
        let lastRefreshed: Date
        let ageSeconds: Int
        let windows: [Limit]
    }

    struct Limit: Decodable, Equatable {
        let label: String
        let usedPercent: Int
        let resetsAt: Date?
        var kind: String? = nil
    }

    let host: String
    let status: Status

    func isCurrent(at now: Date) -> Bool {
        abs(now.timeIntervalSince(status.generatedAt)) <= 120
    }

    static func decode(_ data: Data, for machine: UsageMac, now: Date) throws -> Self {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let report = try decoder.decode(Self.self, from: data)
        guard report.host == machine.name, report.status.schema == 2,
              report.isCurrent(at: now),
              Set(report.status.accounts.map(\.id)).count == report.status.accounts.count
        else { throw MacUsageReader.Failure.invalidReport }
        return report
    }
}

struct UsageMac: Decodable, Identifiable, Hashable {
    struct OS: Decodable, Hashable { let family: String }
    let id: String
    let name: String
    let os: OS?

    static func available(in data: Data) throws -> [Self] {
        let machines = try JSONDecoder().decode([Self].self, from: data).filter {
            $0.os?.family == "macos" && MacSessionLink.validID($0.id, prefix: "host_") && !$0.name.isEmpty
        }
        guard Set(machines.map(\.id)).count == machines.count else { throw MacUsageReader.Failure.invalidReport }
        return machines
    }
}

/// A shortcut identifies one existing bb terminal. A replacement shell in
/// the same thread is a different session and must be linked separately.
struct MacSessionLink: Codable, Equatable {
    let id: String
    let hostId: String
    let threadId: String
    let createdAt: Int64

    var reference: String { "@thread:" + threadId }

    static func validID(_ value: String, prefix: String) -> Bool {
        let suffix = value.dropFirst(prefix.count)
        return value.hasPrefix(prefix) && (1...64).contains(suffix.count)
            && suffix.utf8.allSatisfy { (97...122).contains($0) || (48...57).contains($0) }
    }

    struct Terminal: Decodable {
        let link: MacSessionLink
        let title: String
        let status: String
        let environmentId: String?
        let initialCwd: String?

        private enum CodingKeys: CodingKey { case title, status, environmentId, initialCwd }

        init(from decoder: Decoder) throws {
            link = try MacSessionLink(from: decoder)
            let values = try decoder.container(keyedBy: CodingKeys.self)
            let name = try values.decode(String.self, forKey: .title)
            let excluded = CharacterSet.controlCharacters.union(.newlines)
            let clean = String(name.unicodeScalars.prefix(100).filter { !excluded.contains($0) })
                .trimmingCharacters(in: .whitespaces)
            title = clean.isEmpty ? link.id : clean
            status = try values.decode(String.self, forKey: .status)
            environmentId = try values.decodeIfPresent(String.self, forKey: .environmentId)
            initialCwd = try values.decodeIfPresent(String.self, forKey: .initialCwd)
        }
    }

    /// Only the four fields above are saved, never a title or a transcript.
    static func saved(for host: String, in defaults: UserDefaults = .standard) -> Self? {
        guard let data = defaults.data(forKey: "bbTerminal.\(host)"),
              let saved = try? JSONDecoder().decode(Self.self, from: data),
              saved.hostId == host else { return nil }
        return saved
    }

    func save(in defaults: UserDefaults = .standard) {
        defaults.set(try? JSONEncoder().encode(self), forKey: "bbTerminal.\(hostId)")
        defaults.removeObject(forKey: "bbStandby.\(hostId)")
    }

    static func forget(host: String, in defaults: UserDefaults = .standard) {
        defaults.removeObject(forKey: "bbTerminal.\(host)")
        defaults.removeObject(forKey: "bbStandby.\(host)")
    }
}

/// Both terminals must be pinned while running. Never infer a successor from
/// the latest session, title, or an error looking up the original terminal.
struct MacSessionPair: Codable, Equatable {
    typealias Terminal = MacSessionLink.Terminal
    let primary: MacSessionLink
    let standby: MacSessionLink
    let environmentId: String

    init(primary first: Terminal, standby second: Terminal) throws {
        guard first.status == "running", second.status == "running",
              let environment = first.environmentId, MacSessionLink.validID(environment, prefix: "env_"),
              second.environmentId == environment,
              let path = first.initialCwd, path.hasPrefix("/"), path == second.initialCwd,
              first.link.hostId == second.link.hostId, first.link.threadId == second.link.threadId,
              first.link.id != second.link.id else { throw MacUsageReader.Failure.invalidReport }
        primary = first.link
        standby = second.link
        environmentId = environment
    }

    struct Selection {
        let terminal: Terminal
        let standbyRunning: Bool
    }

    /// bb omits closed terminals from a thread listing. A successful listing
    /// with a verified peer is required before moving to that peer.
    func select(from terminals: [Terminal]) throws -> Selection {
        func active(_ link: MacSessionLink) throws -> Terminal? {
            let matches = terminals.filter { $0.link.id == link.id }
            guard let result = matches.first else { return nil }
            guard matches.count == 1, result.link == link, result.environmentId == environmentId else {
                throw MacUsageReader.Failure.invalidReport
            }
            switch result.status {
            case "running": return result
            case "exited": return nil
            default: throw MacUsageReader.Failure.unavailable
            }
        }
        let first = try active(primary)
        let second = try active(standby)
        guard let terminal = first ?? second else { throw MacUsageReader.Failure.unavailable }
        return Selection(terminal: terminal, standbyRunning: second != nil)
    }

    func save(in defaults: UserDefaults = .standard) {
        primary.save(in: defaults)
        defaults.set(try? JSONEncoder().encode(self), forKey: "bbStandby.\(primary.hostId)")
    }

    static func saved(for primary: MacSessionLink, in defaults: UserDefaults = .standard) -> Self? {
        guard let data = defaults.data(forKey: "bbStandby.\(primary.hostId)"),
              let pair = try? JSONDecoder().decode(Self.self, from: data), pair.primary == primary,
              pair.standby.hostId == primary.hostId, pair.standby.threadId == primary.threadId,
              pair.standby.id != primary.id, MacSessionLink.validID(pair.standby.id, prefix: "term_"),
              MacSessionLink.validID(pair.environmentId, prefix: "env_") else { return nil }
        return pair
    }
}

/// Only started on explicit request. Executables and arguments are separate:
/// no machine name, workspace path or report text is evaluated by a shell.
struct MacUsageReader: Sendable {
    enum Failure: Error { case unavailable, invalidReport }
    let executable: URL
    /// Only set for an explicitly selected, locally enrolled bb connection.
    /// bb resolves its own credentials. No changes to the app's environment.
    var dataDirectory: URL? = nil

    static var installed: Self? {
        let home = FileManager.default.homeDirectoryForCurrentUser
        let paths = [
            home.appendingPathComponent(".local/bin/bb"),
            URL(fileURLWithPath: "/opt/homebrew/bin/bb"),
            URL(fileURLWithPath: "/usr/local/bin/bb")
        ]
        return paths.first { FileManager.default.isExecutableFile(atPath: $0.path) }.map { Self(executable: $0) }
    }

    func machines() async throws -> [UsageMac] {
        try await UsageMac.available(in: run(["machine", "list", "--json"]))
    }

    func report(for machine: UsageMac) async throws -> MacUsageReport {
        guard MacSessionLink.validID(machine.id, prefix: "host_") else { throw Failure.invalidReport }
        let data = try await run(["lifeboat", "status", "--host", machine.id, "--json"])
        return try MacUsageReport.decode(data, for: machine, now: Date())
    }

    func terminal(id: String, on host: String, matching saved: MacSessionLink? = nil) async throws -> MacSessionLink.Terminal {
        guard MacSessionLink.validID(id, prefix: "term_"),
              MacSessionLink.validID(host, prefix: "host_") else { throw Failure.invalidReport }
        let data = try await run(["terminal", "show", id, "--json"])
        let terminal = try JSONDecoder().decode(MacSessionLink.Terminal.self, from: data)
        guard terminal.status == "running", terminal.link.id == id, terminal.link.hostId == host,
              MacSessionLink.validID(terminal.link.threadId, prefix: "thr_"),
              terminal.link.createdAt > 0, saved == nil || saved == terminal.link else {
            throw Failure.invalidReport
        }
        return terminal
    }

    func selection(for pair: MacSessionPair) async throws -> MacSessionPair.Selection {
        struct Listing: Decodable { let sessions: [MacSessionLink.Terminal] }
        guard MacSessionLink.validID(pair.primary.threadId, prefix: "thr_") else { throw Failure.invalidReport }
        let data = try await run(["terminal", "list", "--thread", pair.primary.threadId, "--json"])
        return try pair.select(from: JSONDecoder().decode(Listing.self, from: data).sessions)
    }

    /// bb opens a thread on connected clients. Never attach, send terminal
    /// input, read scrollback or spawn a new session on the user's behalf.
    func openThread(for link: MacSessionLink) async throws {
        struct Receipt: Decodable { let threadId: String; let delivered: Int }
        _ = try await terminal(id: link.id, on: link.hostId, matching: link)
        try Task.checkCancellation()
        let data = try await run(["thread", "open", link.threadId, "--json"])
        let receipt = try JSONDecoder().decode(Receipt.self, from: data)
        guard receipt.threadId == link.threadId, receipt.delivered > 0 else { throw Failure.unavailable }
    }

    private func run(_ arguments: [String]) async throws -> Data {
        try await withCheckedThrowingContinuation { continuation in
            DispatchQueue.global(qos: .utility).async {
                let process = Process()
                let pipe = Pipe()
                process.executableURL = executable
                if let dataDirectory {
                    var environment = ProcessInfo.processInfo.environment.filter { !$0.key.hasPrefix("BB_") }
                    environment["BB_DATA_DIR"] = dataDirectory.path
                    process.environment = environment
                }
                process.arguments = arguments
                process.currentDirectoryURL = FileManager.default.homeDirectoryForCurrentUser
                process.standardInput = FileHandle.nullDevice
                process.standardError = FileHandle.nullDevice
                process.standardOutput = pipe
                do {
                    try process.run()
                    let timeout = DispatchWorkItem { if process.isRunning { process.terminate() } }
                    DispatchQueue.global().asyncAfter(deadline: .now() + 15, execute: timeout)
                    defer { timeout.cancel() }
                    var output = Data()
                    while let chunk = try pipe.fileHandleForReading.read(upToCount: 65536), !chunk.isEmpty {
                        guard output.count + chunk.count <= 1_048_576 else {
                            throw Failure.invalidReport
                        }
                        output.append(chunk)
                    }
                    process.waitUntilExit()
                    guard process.terminationStatus == 0 else { throw Failure.unavailable }
                    continuation.resume(returning: output)
                } catch {
                    if process.isRunning { process.terminate() }
                    continuation.resume(throwing: Failure.unavailable)
                }
            }
        }
    }
}
