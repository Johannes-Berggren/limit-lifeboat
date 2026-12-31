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
    }

    let host: String
    let status: Status

    static func decode(_ data: Data, for machine: UsageMac, now: Date) throws -> Self {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let report = try decoder.decode(Self.self, from: data)
        guard report.host == machine.name, report.status.schema == 2,
              abs(now.timeIntervalSince(report.status.generatedAt)) <= 120,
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
        try JSONDecoder().decode([Self].self, from: data).filter {
            $0.os?.family == "macos" && $0.id.hasPrefix("host_") && !$0.name.isEmpty
        }
    }
}

/// Only started on explicit request. Executables and arguments are separate:
/// no machine name, workspace path or report text is evaluated by a shell.
struct MacUsageReader: Sendable {
    enum Failure: Error { case unavailable, invalidReport }
    let executable: URL

    static var installed: Self? {
        let home = FileManager.default.homeDirectoryForCurrentUser
        let paths = [
            home.appendingPathComponent(".local/bin/bb"),
            URL(fileURLWithPath: "/opt/homebrew/bin/bb"),
            URL(fileURLWithPath: "/usr/local/bin/bb")
        ]
        return paths.first { FileManager.default.isExecutableFile(atPath: $0.path) }.map(Self.init)
    }

    func machines() async throws -> [UsageMac] {
        try await UsageMac.available(in: run(["machine", "list", "--json"]))
    }

    func report(for machine: UsageMac) async throws -> MacUsageReport {
        let data = try await run(["lifeboat", "status", "--host", machine.id, "--json"])
        return try MacUsageReport.decode(data, for: machine, now: Date())
    }

    private func run(_ arguments: [String]) async throws -> Data {
        try await withCheckedThrowingContinuation { continuation in
            DispatchQueue.global(qos: .utility).async {
                let process = Process()
                let pipe = Pipe()
                process.executableURL = executable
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
