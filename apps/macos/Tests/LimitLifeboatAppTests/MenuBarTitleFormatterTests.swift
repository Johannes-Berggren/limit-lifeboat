import AppKit
@testable import LimitLifeboat
import LimitLifeboatCore
import XCTest

final class MenuBarTitleFormatterTests: XCTestCase {
    func testCompactMenuBarHidesUsageTitle() {
        let title = MenuBarTitleFormatter.attributedTitle(
            summary: makeSummary(
                groups: [
                    MenuBarProviderLimits(
                        provider: .claude,
                        limits: [
                            MenuBarLimitValue(label: "S", usedPercent: 25, riskLevel: .healthy),
                            MenuBarLimitValue(label: "W", usedPercent: 85, riskLevel: .warning)
                        ]
                    )
                ]
            ),
            compactMenuBarEnabled: true
        )

        XCTAssertEqual(title.string, "")
        XCTAssertEqual(title.length, 0)
    }

    func testCompactMenuBarHidesMemoryTag() {
        let title = MenuBarTitleFormatter.attributedTitle(
            summary: makeSummary(groups: []),
            memoryLevel: .critical,
            compactMenuBarEnabled: true
        )

        XCTAssertEqual(title.string, "")
        XCTAssertEqual(title.length, 0)
    }

    func testBuildTagComesFirstAndSurvivesTheCompactMenuBar() {
        let summary = makeSummary(groups: [], compactValue: "85%", riskLevel: .warning)

        XCTAssertEqual(
            MenuBarTitleFormatter.attributedTitle(summary: summary, memoryLevel: .ok, buildTag: "DEV").string,
            "DEV LIMIT 85%"
        )
        XCTAssertEqual(
            MenuBarTitleFormatter.attributedTitle(
                summary: summary,
                memoryLevel: .critical,
                compactMenuBarEnabled: true,
                buildTag: "DEV"
            ).string,
            "DEV"
        )
    }

    func testFormatsClaudeOnlyTitle() {
        let title = MenuBarTitleFormatter.attributedTitle(
            summary: makeSummary(
                groups: [
                    MenuBarProviderLimits(
                        provider: .claude,
                        limits: [
                            MenuBarLimitValue(label: "S", usedPercent: 25, riskLevel: .healthy),
                            MenuBarLimitValue(label: "W", usedPercent: 85, riskLevel: .warning)
                        ]
                    )
                ]
            )
        )

        XCTAssertEqual(title.string, "CL S 75% W 15%")
    }

    func testFormatsCodexOnlyTitle() {
        let title = MenuBarTitleFormatter.attributedTitle(
            summary: makeSummary(
                groups: [
                    MenuBarProviderLimits(
                        provider: .codex,
                        limits: [
                            MenuBarLimitValue(label: "S", usedPercent: 41, riskLevel: .healthy)
                        ]
                    )
                ]
            )
        )

        XCTAssertEqual(title.string, "CX S 59%")
    }

    func testFormatsDualProviderTitleWithCompactSpacing() {
        let title = MenuBarTitleFormatter.attributedTitle(
            summary: makeSummary(
                groups: [
                    MenuBarProviderLimits(
                        provider: .claude,
                        limits: [
                            MenuBarLimitValue(label: "S", usedPercent: 25, riskLevel: .healthy),
                            MenuBarLimitValue(label: "W", usedPercent: 85, riskLevel: .warning)
                        ]
                    ),
                    MenuBarProviderLimits(
                        provider: .codex,
                        limits: [
                            MenuBarLimitValue(label: "S", usedPercent: 91, riskLevel: .warning),
                            MenuBarLimitValue(label: "W", usedPercent: 20, riskLevel: .healthy)
                        ]
                    )
                ]
            )
        )

        XCTAssertEqual(title.string, "CL S 75% W 15% · CX S 9% W 80%")
    }

    func testFormatsUnavailableProviderUsage() {
        let title = MenuBarTitleFormatter.attributedTitle(
            summary: makeSummary(
                groups: [
                    MenuBarProviderLimits(provider: .claude, limits: [])
                ]
            )
        )

        XCTAssertEqual(title.string, "CL ?")
    }

    func testFormatsNoActiveProviderFallback() {
        let title = MenuBarTitleFormatter.attributedTitle(
            summary: makeSummary(groups: [], compactValue: "85%", riskLevel: .warning)
        )

        XCTAssertEqual(title.string, "LIMIT 85%")
    }

    func testProviderLabelsAreBoldUnkernedTextWithoutAttachments() throws {
        let title = MenuBarTitleFormatter.attributedTitle(
            summary: makeSummary(
                groups: [
                    MenuBarProviderLimits(
                        provider: .claude,
                        limits: [
                            MenuBarLimitValue(label: "S", usedPercent: 25, riskLevel: .healthy)
                        ]
                    ),
                    MenuBarProviderLimits(
                        provider: .codex,
                        limits: [
                            MenuBarLimitValue(label: "W", usedPercent: 85, riskLevel: .warning)
                        ]
                    )
                ]
            )
        )

        for abbreviation in ["CL", "CX"] {
            let range = (title.string as NSString).range(of: abbreviation)
            XCTAssertNotEqual(range.location, NSNotFound)
            let font = try XCTUnwrap(title.attribute(.font, at: range.location, effectiveRange: nil) as? NSFont)
            XCTAssertEqual(font.pointSize, 9)
            XCTAssertTrue(font.fontDescriptor.symbolicTraits.contains(.bold))
            XCTAssertNil(title.attribute(.kern, at: range.location, effectiveRange: nil))
        }

        var containsAttachment = false
        title.enumerateAttribute(
            .attachment,
            in: NSRange(location: 0, length: title.length)
        ) { value, _, _ in
            containsAttachment = containsAttachment || value != nil
        }
        XCTAssertFalse(containsAttachment)
    }

    func testMemoryTagYieldsToTheMemoryGraph() {
        let summary = makeSummary(groups: [])

        let tagged = MenuBarTitleFormatter.attributedTitle(summary: summary, memoryLevel: .critical)
        let graphed = MenuBarTitleFormatter.attributedTitle(
            summary: summary,
            memoryLevel: .critical,
            showsMemoryTag: false
        )

        XCTAssertTrue(tagged.string.hasSuffix(" · MEM"))
        XCTAssertFalse(graphed.string.contains("MEM"))
    }

    private func makeSummary(
        groups: [MenuBarProviderLimits],
        compactValue: String = "–",
        riskLevel: RiskLevel = .unknown
    ) -> MenuBarSummary {
        MenuBarSummary(
            claudeValue: "–",
            codexValue: "–",
            accessibilityText: "Test usage",
            riskLevel: riskLevel,
            compactValue: compactValue,
            activeProviderLimits: groups
        )
    }
}
