import AppKit
import Combine
import LimitLifeboatCore
import SwiftUI

@MainActor
final class MenuBarController: NSObject, NSPopoverDelegate {
    private let state: AppState
    private let statusItem: NSStatusItem
    private let popover: NSPopover
    private let macSource = MacMenuSource()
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
                macSource: macSource,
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
        macSource.objectWillChange
            .receive(on: RunLoop.main)
            .sink { [weak self] in self?.redraw() }
            .store(in: &cancellables)
        macSource.$remote.removeDuplicates().dropFirst()
            .sink { [weak self] remote in
                guard let self, self.popover.isShown else { return }
                state.setAuthObservationInteractive(!remote)
                if !remote { state.refreshIfStale() }
            }
            .store(in: &cancellables)
        // Expire individual quota windows between reports, including after wake.
        Timer.publish(every: 15, on: .main, in: .common).autoconnect()
            .sink { [weak self] _ in
                guard let self, self.macSource.remote || self.macSource.hasPinnedMac else { return }
                self.redraw()
            }
            .store(in: &cancellables)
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
            showPopover(forLocalNotification: false)
        }
    }

    /// Opens the popover if it is not already shown — the landing spot for a
    /// tapped notification body.
    func showPopover(forLocalNotification: Bool = true) {
        if forLocalNotification, macSource.remote { macSource.showLocal() }
        guard !popover.isShown, let button = statusItem.button else {
            return
        }
        state.setAuthObservationInteractive(!macSource.remote)
        popover.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
        popover.contentViewController?.view.window?.makeKey()
        state.notificationPermission.refresh()
        if !macSource.remote { state.refreshIfStale() }
    }

    func popoverDidClose(_ notification: Notification) {
        state.setAuthObservationInteractive(false)
    }

    private func redraw() {
        updateStatusItem(
            summary: state.menuBarSummary,
            compactMenuBarEnabled: state.settings.compactMenuBarEnabled
        )
    }

    private func updateStatusItem(
        summary: MenuBarSummary,
        compactMenuBarEnabled: Bool
    ) {
        guard let button = statusItem.button else {
            return
        }

        let remote = macSource.remote
        let summary = remote ? (macSource.report?.menuSummary(now: Date()) ?? .empty) : summary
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
        let showsGraph = !remote && state.settings.memoryGraphEnabled && !compactMenuBarEnabled
        let trend = state.sessionMonitor.trend
        button.image = showsGraph
            ? MenuBarSparkline.image(icon: image, trend: trend, level: memoryLevel)
            : image
        let memoryNote = MenuBarTitleFormatter.memoryNote(for: memoryLevel)
        let usageNote = showsGraph ? MenuBarTitleFormatter.memoryUsageNote(for: trend.latest) : nil
        let sourceName = remote ? macSource.machine?.name ?? "Remote Mac" : nil
        let accessibilityText = [sourceName, summary.accessibilityText, usageNote, memoryNote]
            .compactMap { $0 }
            .joined(separator: ". ")
        let variant = ApplicationVariant.current
        button.toolTip = "\(variant.displayName)\n\(accessibilityText)"
        button.setAccessibilityLabel("\(variant.displayName). \(accessibilityText)")
        button.contentTintColor = nil
        // Status items grow to the left. The item's right edge tells us how
        // much space is still free after the other menu extras are laid out.
        let budget = MenuBarTitleFormatter.titleBudget(
            itemFrame: button.window?.frame, rightArea: button.window?.screen?.auxiliaryTopRightArea
        )
        // Keep the way back to the pinned Mac accessible when the local
        // account title is wider and would move the popover into overflow.
        let title = MenuBarTitleFormatter.attributedTitle(
            summary: summary,
            memoryLevel: memoryLevel,
            showsMemoryTag: !showsGraph,
            compactMenuBarEnabled: compactMenuBarEnabled,
            buildTag: variant.menuBarTag,
            remote: remote,
            titleBudget: (remote || macSource.hasPinnedMac) ? budget : nil
        )
        button.imagePosition = title.length == 0 ? .imageOnly : .imageLeading
        button.attributedTitle = title
    }
}

enum MenuBarTitleFormatter {
    static func titleBudget(itemFrame: NSRect?, rightArea: NSRect?) -> CGFloat? {
        guard let itemFrame, let rightArea, !itemFrame.isEmpty, !rightArea.isEmpty,
              itemFrame.maxX > rightArea.minX, itemFrame.maxX <= rightArea.maxX else { return nil }
        // Reserve roughly one menu-bar height for the lifebuoy and padding,
        // and two for the system controls and inset adjacent to the camera.
        return max(0, itemFrame.maxX - rightArea.minX - 3 * rightArea.height)
    }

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
        buildTag: String? = nil,
        remote: Bool = false,
        titleBudget: CGFloat? = nil
    ) -> NSAttributedString {
        let title = NSMutableAttributedString()
        if let buildTag {
            title.append(NSAttributedString(
                string: compactMenuBarEnabled && !remote ? buildTag : "\(buildTag) ",
                attributes: [
                    .font: NSFont.systemFont(ofSize: 9, weight: .bold),
                    .foregroundColor: NSColor.systemPurple
                ]
            ))
        }
        if remote {
            title.append(NSAttributedString(
                string: "REMOTE",
                attributes: [
                    .font: NSFont.systemFont(ofSize: 9, weight: .bold),
                    .foregroundColor: NSColor.systemBlue
                ]
            ))
        }
        guard !compactMenuBarEnabled else { return title }

        let limits = attributedTitle(summary: summary)
        let gap = NSAttributedString(string: " ", attributes: [.font: NSFont.systemFont(ofSize: 9)])
        if let titleBudget,
           title.size().width + (remote ? gap.size().width : 0) + limits.size().width > titleBudget {
            if title.length > 0 {
                title.addAttribute(.font, value: NSFont.systemFont(ofSize: 9, weight: .bold, width: .condensed),
                                   range: NSRange(location: 0, length: title.length))
            }
            let short = shortLimits(summary.activeProviderLimits, afterBadge: remote)
            if title.size().width + short.size().width <= titleBudget {
                title.append(short)
            }
        } else {
            if remote { title.append(gap) }
            title.append(limits)
        }
        guard showsMemoryTag, memoryLevel > .ok else {
            return title
        }
        title.append(NSAttributedString(
            string: title.length == 0 ? "" : " · ",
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

    /// Keep the tightest named window per provider. All other windows
    /// remain in the tooltip, VoiceOver description and popover.
    private static func shortLimits(_ groups: [MenuBarProviderLimits], afterBadge: Bool) -> NSAttributedString {
        let title = NSMutableAttributedString()
        for group in groups {
            let limit = group.limits.min { $0.leftPercent < $1.leftPercent }
            title.append(NSAttributedString(
                string: (afterBadge || title.length > 0 ? " " : "") + providerAbbreviation(for: group.provider)
                    + " " + (limit?.label ?? ""),
                attributes: [.font: NSFont.systemFont(ofSize: 9, weight: .bold, width: .compressed),
                             .foregroundColor: NSColor.secondaryLabelColor]
            ))
            title.append(NSAttributedString(
                string: limit.map { "\($0.leftPercent)%" } ?? "?",
                attributes: [.font: NSFont.systemFont(ofSize: 11, weight: .semibold, width: .compressed),
                             .foregroundColor: paletteColor(for: limit?.riskLevel ?? .unknown) ?? NSColor.labelColor]
            ))
        }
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
