import XCTest
@testable import LimitLifeboat

final class MacUsageTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1000)
    private let mac = UsageMac(id: "host_test", name: "Office", os: .init(family: "macos"))

    func testFiltersMachinesAndNeverTreatsNamesAsCommands() throws {
        let data = Data(#"""
        [
          {"id":"host_one","name":"Mac (one)","os":{"family":"macos"},"status":"connected"},
          {"id":"host_two","name":"Mac two","os":{"family":"macos"},"status":"disconnected"},
          {"id":"host_pc","name":"PC","os":{"family":"linux"},"status":"connected"},
          {"id":"--help","name":"Unknown","os":{"family":"macos"},"status":"connected"}
        ]
        """#.utf8)
        XCTAssertEqual(try UsageMac.available(in: data).map(\.id), ["host_one", "host_two"])
    }

    func testMembershipsWithTheSameAddressRemainSeparate() throws {
        let report = try MacUsageReport.decode(data(), for: mac, now: now)
        XCTAssertEqual(report.status.accounts.map(\.plan), ["Max", "Team"])
        XCTAssertEqual(report.status.accounts.map(\.isActive), [true, false])
        let first = report.status.accounts[0]
        XCTAssertEqual(first.display(now: now), .limits([.init(label: "Weekly", usedPercent: 33, resetsAt: nil)]))
        XCTAssertEqual(first.display(now: now.addingTimeInterval(1801)), .unavailable("Reading is old"))
        XCTAssertEqual(report.status.accounts[1].display(now: now), .unavailable("No reading yet"))
    }

    func testExpiredLoginAndOldReadingsSuppressCurrentLookingNumbers() throws {
        for issue in ["needs_login", "stale_reading", "authorization_required", "unknown_warning"] {
            let report = try MacUsageReport.decode(data(issue: issue), for: mac, now: now)
            guard case .unavailable = report.status.accounts[0].display(now: now) else {
                return XCTFail("Unexpected percentages for \(issue)")
            }
        }
        let old = try MacUsageReport.decode(data(age: 1900), for: mac, now: now)
        XCTAssertEqual(old.status.accounts[0].display(now: now), .unavailable("Reading is old"))
    }

    func testRejectsMismatchedHostUnknownSchemaDuplicateIDsAndStaleEnvelope() {
        XCTAssertThrowsError(try MacUsageReport.decode(data(host: "Home"), for: mac, now: now))
        XCTAssertThrowsError(try MacUsageReport.decode(data(schema: 1), for: mac, now: now))
        XCTAssertThrowsError(try MacUsageReport.decode(data(secondID: "one"), for: mac, now: now))
        XCTAssertThrowsError(try MacUsageReport.decode(data(), for: mac, now: now.addingTimeInterval(121)))
        XCTAssertThrowsError(try MacUsageReport.decode(Data(), for: mac, now: now))
    }

    private func data(
        host: String = "Office", schema: Int = 2, secondID: String = "two",
        issue: String? = nil, age: Int = 0
    ) -> Data {
        let issues = issue.map { #"[{"code":"\#($0)","severity":"warning"}]"# } ?? "[]"
        return Data(#"""
        {"host":"\#(host)","status":{"schema":\#(schema),"generatedAt":"1970-01-01T00:16:40Z",
          "app":{"running":true},"accounts":[
            {"id":"one","label":"Work","isActive":true,"provider":"claude","plan":"Max",
             "email":"user@example.com","issues":\#(issues),
             "reading":{"risk":"healthy","lastRefreshed":"1970-01-01T00:16:40Z","ageSeconds":\#(age),
                        "windows":[{"label":"Weekly","usedPercent":33},
                                   {"label":"Session","usedPercent":99,"resetsAt":"1970-01-01T00:16:40Z"},
                                   {"label":"Invalid","usedPercent":101}]}},
            {"id":"\#(secondID)","label":"Team","isActive":false,"provider":"claude","plan":"Team",
             "email":"user@example.com","issues":[]}
          ]},"sessions":{"unrelated":"ignored"}}
        """#.utf8)
    }
}
