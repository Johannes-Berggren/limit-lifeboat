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

    func testMenuExtraUsesOnlyCurrentRemoteDefaultsAndMarksItsSource() throws {
        let report = try MacUsageReport.decode(data(), for: mac, now: now)
        let summary = report.menuSummary(now: now)
        XCTAssertEqual(summary.activeProviderLimits.map(\.provider), [.claude])
        XCTAssertEqual(summary.activeProviderLimits.first?.limits.map(\.leftPercent), [67])
        XCTAssertEqual(MenuBarTitleFormatter.attributedTitle(
            summary: summary, memoryLevel: .ok, remote: true
        ).string, "REMOTE CL W 67%")
        XCTAssertEqual(MenuBarTitleFormatter.attributedTitle(
            summary: summary, memoryLevel: .ok, compactMenuBarEnabled: true, buildTag: "DEV", remote: true
        ).string, "DEV REMOTE")
        XCTAssertEqual(report.menuSummary(now: now.addingTimeInterval(121)), .empty)
        let closed = String(decoding: data(), as: UTF8.self)
            .replacingOccurrences(of: #""running":true"#, with: #""running":false"#)
        XCTAssertEqual(try MacUsageReport.decode(Data(closed.utf8), for: mac, now: now).menuSummary(now: now), .empty)
        let expired = try MacUsageReport.decode(data(issue: "needs_login"), for: mac, now: now)
        XCTAssertEqual(expired.menuSummary(now: now).activeProviderLimits.first?.limits, [])
    }

    func testRemoteSummaryIncludesBothProvidersAndDistinctLimits() throws {
        let response = Data(#"""
        {"host":"Office","status":{"schema":2,"generatedAt":"1970-01-01T00:16:40Z",
          "app":{"running":true},"accounts":[
          {"id":"one","label":"Work","isActive":true,"provider":"claude","issues":[],
           "reading":{"risk":"healthy","lastRefreshed":"1970-01-01T00:16:40Z","ageSeconds":0,
            "windows":[{"kind":"weekly","label":"Weekly (all models)","usedPercent":11},
                       {"kind":"weeklyScoped","label":"Weekly (Fable)","usedPercent":90}]}},
          {"id":"two","label":"Other","isActive":true,"provider":"codex","issues":[],
           "reading":{"risk":"healthy","lastRefreshed":"1970-01-01T00:16:40Z","ageSeconds":0,
            "windows":[{"kind":"session","label":"Session (5h)","usedPercent":5,"resetsAt":"1970-01-01T00:16:42Z"}]}}
        ]}}
        """#.utf8)
        let report = try MacUsageReport.decode(response, for: mac, now: now)
        let summary = report.menuSummary(now: now)
        XCTAssertEqual(MenuBarTitleFormatter.attributedTitle(summary: summary, memoryLevel: .ok, remote: true).string,
                       "REMOTE CL W 89% F 10% · CX S 95%")
        let right = CGRect(x: 950, y: 1070, width: 750, height: 38)
        func title(at edge: CGFloat) -> String {
            let frame = CGRect(x: edge - 200, y: 1070, width: 200, height: 38)
            let budget = MenuBarTitleFormatter.titleBudget(itemFrame: frame, rightArea: right)
            return MenuBarTitleFormatter.attributedTitle(
                summary: summary, memoryLevel: .ok, remote: true, titleBudget: budget
            ).string
        }
        XCTAssertEqual(title(at: 1125), "REMOTE")
        XCTAssertEqual(title(at: 1190), "REMOTE CL F10% CX S95%")
        XCTAssertEqual(title(at: 1330), "REMOTE CL W 89% F 10% · CX S 95%")
        XCTAssertNil(MenuBarTitleFormatter.titleBudget(itemFrame: right, rightArea: nil))
        let narrow = MenuBarTitleFormatter.attributedTitle(
            summary: summary, memoryLevel: .ok, remote: true, titleBudget: 125
        )
        XCTAssertEqual(narrow.string, "REMOTE CL F10% CX S95%")
        XCTAssertLessThanOrEqual(narrow.size().width, 125)
        var full = summary
        for i in full.activeProviderLimits.indices {
            full.activeProviderLimits[i].limits[0].usedPercent = 0
            full.activeProviderLimits[i].limits = [full.activeProviderLimits[i].limits[0]]
        }
        let widest = MenuBarTitleFormatter.attributedTitle(
            summary: full, memoryLevel: .ok, remote: true, titleBudget: 125
        )
        XCTAssertEqual(widest.string, "REMOTE CL W100% CX S100%")
        XCTAssertLessThanOrEqual(widest.size().width, 125)
        XCTAssertEqual(MenuBarTitleFormatter.attributedTitle(
            summary: summary, memoryLevel: .ok
        ).string, "CL W 89% F 10% · CX S 95%")
        XCTAssertEqual(MenuBarTitleFormatter.attributedTitle(
            summary: summary, memoryLevel: .ok, titleBudget: 125
        ).string, "CL F10% CX S95%")
        XCTAssertEqual(MenuBarTitleFormatter.attributedTitle(
            summary: summary, memoryLevel: .ok, titleBudget: 52
        ).string, "")
        let reset = report.menuSummary(now: now.addingTimeInterval(2))
        XCTAssertEqual(MenuBarTitleFormatter.attributedTitle(
            summary: reset, memoryLevel: .ok, remote: true, titleBudget: 125
        ).string, "REMOTE CL F10% CX ?")
        XCTAssertEqual(report.menuSummary(now: now.addingTimeInterval(2)).activeProviderLimits.last?.limits, [])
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
