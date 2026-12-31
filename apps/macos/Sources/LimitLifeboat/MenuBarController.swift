import AppKit
import Combine
import LimitLifeboatCore
import SwiftUI

@MainActor
final class MenuBarController: NSObject, NSPopoverDelegate {
    private let state: AppState
    private let statusItem: NSStatusItem
    private let popover: NSPopover
    private var cancellables: Set<AnyCancellable> = []
    private var memoryLevel: MemoryGuardLevel = .ok

    init(state: AppState) {
        self.state = state
        self.statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        self.popover = NSPopover()
        super.init()
        popover.behavior = .transient
        popover.delegate = self
        popover.contentSize = NSSize(width: DS.Popover.width, height: DS.Popover.height)
        popover.contentViewController = NSHostingController(
            rootView: MenuRootView(
                state: state,
                settings: state.settings,
                updater: state.updater,
                sessions: state.sessionMonitor,
                notifications: state.notificationPermission
            )
        )

        if let button = statusItem.button {
            button.imagePosition = .imageLeading
            button.target = self
            button.action = #selector(togglePopover(_:))
        }

        updateStatusItem(
            summary: state.menuBarSummary,
            compactMenuBarEnabled: state.settings.compactMenuBarEnabled
        )
        Publishers.CombineLatest(
            state.$menuBarSummary,
            state.settings.$compactMenuBarEnabled
        )
            .receive(on: RunLoop.main)
            .sink { [weak self] summary, compactMenuBarEnabled in
                self?.updateStatusItem(
                    summary: summary,
                    compactMenuBarEnabled: compactMenuBarEnabled
                )
            }
            .store(in: &cancellables)
        state.sessionMonitor.$assessment
            .map { $0.isActionable ? $0.level : .ok }
            .removeDuplicates()
            .receive(on: RunLoop.main)
            .sink { [weak self] level in
                self?.memoryLevel = level
                self?.updateStatusItem(
                    summary: state.menuBarSummary,
                    compactMenuBarEnabled: state.settings.compactMenuBarEnabled
                )
            }
            .store(in: &cancellables)
        // Emits on willSet, so redraw on the next main-loop turn, once the
        // new trend or setting is readable.
        state.sessionMonitor.$trend
            .map { _ in () }
            .merge(with: state.settings.$memoryGraphEnabled.removeDuplicates().map { _ in () })
            .receive(on: RunLoop.main)
            .sink { [weak self] in
                self?.updateStatusItem(
                    summary: state.menuBarSummary,
                    compactMenuBarEnabled: state.settings.compactMenuBarEnabled
                )
            }
            .store(in: &cancellables)
    }

    @objc private func togglePopover(_ sender: AnyObject?) {
        if popover.isShown {
            popover.performClose(sender)
        } else {
            showPopover()
        }
    }

    /// Opens the popover if it is not already shown — the landing spot for a
    /// tapped notification body.
    func showPopover() {
        guard !popover.isShown, let button = statusItem.button else {
            return
        }
        state.setAuthObservationInteractive(true)
        popover.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
        popover.contentViewController?.view.window?.makeKey()
        state.notificationPermission.refresh()
        state.refreshIfStale()
    }

    func popoverDidClose(_ notification: Notification) {
        state.setAuthObservationInteractive(false)
    }

    private func updateStatusItem(
        summary: MenuBarSummary,
        compactMenuBarEnabled: Bool
    ) {
        guard let button = statusItem.button else {
            return
        }

        var image = NSImage(
            systemSymbolName: "lifepreserver.fill",
            accessibilityDescription: summary.accessibilityText
        )
        // Keep the lifebuoy blue as a stable product mark. Each adjacent quota
        // value carries its own state color, so one exhausted scoped limit does
        // not recolor or obscure the other active limits.
        image = image?.withSymbolConfiguration(
            NSImage.SymbolConfiguration(paletteColors: [.systemBlue])
        )
        image?.isTemplate = false
        let showsGraph = state.settings.memoryGraphEnabled && !compactMenuBarEnabled
        let trend = state.sessionMonitor.trend
        button.image = showsGraph
            ? MenuBarSparkline.image(icon: image, trend: trend, level: memoryLevel)
            : image
        let memoryNote = MenuBarTitleFormatter.memoryNote(for: memoryLevel)
        let usageNote = showsGraph ? MenuBarTitleFormatter.memoryUsageNote(for: trend.latest) : nil
        let accessibilityText = [summary.accessibilityText, usageNote, memoryNote]
            .compactMap { $0 }
            .joined(separator: ". ")
        let variant = ApplicationVariant.current
        button.toolTip = "\(variant.displayName)\n\(accessibilityText)"
        button.setAccessibilityLabel("\(variant.displayName). \(accessibilityText)")
        button.contentTintColor = nil
        button.imagePosition = compactMenuBarEnabled && variant.menuBarTag == nil ? .imageOnly : .imageLeading
        // The tinted graph already carries the Memory Guard state.
        button.attributedTitle = MenuBarTitleFormatter.attributedTitle(
            summary: summary,
            memoryLevel: memoryLevel,
            showsMemoryTag: !showsGraph,
            compactMenuBarEnabled: compactMenuBarEnabled,
            buildTag: variant.menuBarTag
        )
    }
}

enum MenuBarTitleFormatter {
    static func memoryNote(for level: MemoryGuardLevel) -> String? {
        switch level {
        case .ok:
            return nil
        case .caution:
            return "Memory is tight for more agent sessions"
        case .critical:
            return "Memory is critically low"
        }
    }

    static func memoryUsageNote(for sample: MemoryTrendSample?) -> String? {
        sample.map { "Memory \(Int(($0.usedFraction * 100).rounded()))% used" }
    }

    /// Appends a colored "MEM" marker while Memory Guard is not OK, so the
    /// warning outlives its notification. `buildTag` goes first and also shows
    /// in the compact menu bar, where it is all that tells two copies apart.
    static func attributedTitle(
        summary: MenuBarSummary,
        memoryLevel: MemoryGuardLevel,
        showsMemoryTag: Bool = true,
        compactMenuBarEnabled: Bool = false,
        buildTag: String? = nil
    ) -> NSAttributedString {
        let title = NSMutableAttributedString()
        if let buildTag {
            title.append(NSAttributedString(
                string: compactMenuBarEnabled ? buildTag : "\(buildTag) ",
                attributes: [
                    .font: NSFont.systemFont(ofSize: 9, weight: .bold),
                    .foregroundColor: NSColor.systemPurple
                ]
            ))
        }
        guard !compactMenuBarEnabled else {
            return title
        }

        title.append(attributedTitle(summary: summary))
        guard showsMemoryTag, memoryLevel > .ok else {
            return title
        }
        title.append(NSAttributedString(
            string: " · ",
            attributes: [
                .font: NSFont.systemFont(ofSize: 10, weight: .regular),
                .foregroundColor: NSColor.tertiaryLabelColor
            ]
        ))
        title.append(NSAttributedString(
            string: "MEM",
            attributes: [
                .font: NSFont.systemFont(ofSize: 9, weight: .bold),
                .foregroundColor: memoryLevel == .critical ? NSColor.systemRed : NSColor.systemOrange
            ]
        ))
        return title
    }

    static func attributedTitle(
        summary: MenuBarSummary,
        compactMenuBarEnabled: Bool = false
    ) -> NSAttributedString {
        guard !compactMenuBarEnabled else {
            return NSAttributedString()
        }

        let providerAttributes: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: 9, weight: .bold),
            .foregroundColor: NSColor.secondaryLabelColor
        ]
        let limitLabelAttributes: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: 10, weight: .medium),
            .foregroundColor: NSColor.secondaryLabelColor
        ]
        let separatorAttributes: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: 10, weight: .regular),
            .foregroundColor: NSColor.tertiaryLabelColor
        ]

        guard !summary.activeProviderLimits.isEmpty else {
            let title = NSMutableAttributedString(string: "LIMIT ", attributes: providerAttributes)
            title.append(valueString(summary.compactValue, riskLevel: summary.riskLevel))
            return title
        }

        let title = NSMutableAttributedString()
        for (providerIndex, group) in summary.activeProviderLimits.enumerated() {
            if providerIndex > 0 {
                title.append(NSAttributedString(string: " · ", attributes: separatorAttributes))
            }
            title.append(NSAttributedString(
                string: "\(providerAbbreviation(for: group.provider)) ",
                attributes: providerAttributes
            ))

            if group.limits.isEmpty {
                title.append(valueString("?", riskLevel: .unknown))
                continue
            }

            for (limitIndex, limit) in group.limits.enumerated() {
                if limitIndex > 0 {
                    title.append(NSAttributedString(string: " ", attributes: separatorAttributes))
                }
                title.append(NSAttributedString(
                    string: "\(limit.label) ",
                    attributes: limitLabelAttributes
                ))
                title.append(valueString("\(limit.leftPercent)%", riskLevel: limit.riskLevel))
            }
        }
        return title
    }

    static func providerAbbreviation(for provider: Provider) -> String {
        switch provider {
        case .claude:
            return "CL"
        case .codex:
            return "CX"
        }
    }

    private static func valueString(_ value: String, riskLevel: RiskLevel) -> NSAttributedString {
        NSAttributedString(
            string: value,
            attributes: [
                .font: NSFont.monospacedDigitSystemFont(ofSize: 11, weight: .semibold),
                .foregroundColor: paletteColor(for: riskLevel) ?? NSColor.labelColor
            ]
        )
    }

    /// The status-item glyph tint for a risk level, or nil to stay monochrome
    /// (template) and follow the menu-bar appearance.
    static func paletteColor(for riskLevel: RiskLevel) -> NSColor? {
        DS.riskNSColor(riskLevel)
    }
}
