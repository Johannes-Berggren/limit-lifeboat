import AppKit
import LimitLifeboatCore
import LimitLifeboatSharing
import ServiceManagement
import SwiftUI

@MainActor
final class SettingsWindowController {
    private var window: NSWindow?
    private var closeObserver: NSObjectProtocol?

    func show(state: AppState) {
        if window == nil {
            let hosting = NSHostingController(
                rootView: SettingsView(
                    settings: state.settings,
                    updater: state.updater,
                    sessionMonitor: state.sessionMonitor,
                    budgetMode: state.budgetMode,
                    notifications: state.notificationPermission,
                    piAccounts: state.piAccounts,
                    sharingVault: state.sharingVault,
                    delivery: state.delivery,
                    exportUsageHistory: { [weak state] in state?.exportAllUsageHistoryCSV() },
                    applicationSupportDirectory: state.applicationSupportDirectory
                )
            )
            // Only enforce a minimum size from the content; without this the
            // hosting controller pins the window to the view's full ideal
            // height, which defeats scrolling and can exceed the screen.
            hosting.sizingOptions = [.minSize]
            let window = NSWindow(contentViewController: hosting)
            window.title = "Limit Lifeboat Settings"
            window.styleMask = [.titled, .closable, .resizable]
            window.isReleasedWhenClosed = false
            // Open at a comfortable height that always fits on screen; the
            // window isn't placed yet so `window.screen` is nil here.
            let visible = NSScreen.main?.visibleFrame.size ?? SettingsView.defaultSize
            window.contentMinSize = SettingsView.minimumSize
            window.setContentSize(NSSize(
                width: min(SettingsView.defaultSize.width, visible.width - 40),
                height: min(SettingsView.defaultSize.height, visible.height - 80)
            ))
            window.center()
            // Drop the window on close so the next open builds a fresh view —
            // otherwise @State (such as the login-item toggle) keeps
            // showing whatever was true the first time it opened.
            closeObserver = NotificationCenter.default.addObserver(
                forName: NSWindow.willCloseNotification,
                object: window,
                queue: .main
            ) { [weak self] _ in
                Task { @MainActor [weak self] in
                    self?.discardWindow()
                }
            }
            self.window = window
        }
        NSApp.activate(ignoringOtherApps: true)
        window?.makeKeyAndOrderFront(nil)
    }

    private func discardWindow() {
        if let closeObserver {
            NotificationCenter.default.removeObserver(closeObserver)
        }
        closeObserver = nil
        window = nil
    }
}

enum LaunchAtLogin {
    /// SMAppService requires a real bundle; guard so an unbundled `swift run`
    /// does not crash (same constraint as notifications).
    static var isSupported: Bool {
        Bundle.main.bundleIdentifier != nil
            && ApplicationVariant.current.supportsLaunchAtLogin
    }

    static var isEnabled: Bool {
        guard isSupported else {
            return false
        }
        return SMAppService.mainApp.status == .enabled
    }

    static func set(enabled: Bool) throws {
        guard isSupported else {
            return
        }
        if enabled {
            try SMAppService.mainApp.register()
        } else {
            try SMAppService.mainApp.unregister()
        }
    }
}

struct SettingsView: View {
    @ObservedObject var settings: SettingsStore
    @ObservedObject var updater: AppUpdater
    @ObservedObject var sessionMonitor: SessionMonitor
    @ObservedObject var budgetMode: BudgetModeModel
    @ObservedObject var notifications: NotificationPermissionModel
    var piAccounts: PiAccounts? = nil
    var sharingVault: SharingVault? = nil
    var delivery: DeliveryClient? = nil
    /// Optional so previews and tests can construct the view without an
    /// AppState behind it.
    var exportUsageHistory: (() -> Void)? = nil
    /// Where the durable event log lives, so diagnostics can include events
    /// that predate this app session. Optional for the same preview/test reason.
    var applicationSupportDirectory: URL? = nil

    @StateObject private var commandLine = CommandLineIntegrationModel()
    @StateObject private var browserConnection = ClaudeBrowserConnectionModel()
    @State private var launchAtLogin = LaunchAtLogin.isEnabled
    @State private var launchAtLoginMessage: String?
    @State private var diagnosticsMessage: String?
    @State private var showingTrustedMacs = false
    @State private var showingDelivery = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    static let minimumSize = NSSize(width: 680, height: 400)
    static let defaultSize = NSSize(width: 804, height: 626)

    @State var selection: SettingsPage = .general
    @State private var query = ""

    private var pages: [SettingsPage] {
        SettingsPage.matching(query, hasPi: piAccounts != nil, hasTool: commandLine.bundledTool != nil,
                              hasVault: sharingVault != nil)
    }

    var body: some View {
        HStack(spacing: 0) {
            SettingsSidebar(
                pages: pages,
                notificationWarning: notifications.notice.delivery?.needsAttention == true,
                selection: $selection,
                query: $query
            )
            Divider()
            if pages.isEmpty {
                ContentUnavailableView.search(text: query)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: DS.Spacing.xl) {
                        Text(selection.rawValue)
                            .font(.title.bold())
                            .accessibilityAddTraits(.isHeader)
                        detail
                    }
                    .padding(DS.Spacing.xl)
                    .frame(maxWidth: 720, alignment: .leading)
                    .frame(maxWidth: .infinity)
                }
                .id(selection)
            }
        }
        .background(CalmWindowBackground())
        .frame(minWidth: Self.minimumSize.width, idealWidth: Self.defaultSize.width,
               minHeight: Self.minimumSize.height, idealHeight: Self.defaultSize.height)
        .onChange(of: pages, initial: true) { _, matches in
            if !matches.contains(selection), let first = matches.first { selection = first }
        }
        .sheet(isPresented: $showingDelivery) {
            if let delivery { DeliveryView(client: delivery) }
        }
        .sheet(isPresented: $showingTrustedMacs) {
            if let sharingVault { TrustedMacsView(vault: sharingVault) }
        }
        .tint(DS.accent)
        .animation(reduceMotion ? nil : DS.Motion.standard, value: launchAtLoginMessage)
        .animation(reduceMotion ? nil : DS.Motion.standard, value: updater.availableVersion)
        .animation(reduceMotion ? nil : DS.Motion.standard, value: diagnosticsMessage)
        .animation(reduceMotion ? nil : DS.Motion.standard, value: notifications.notice)
        .onAppear { notifications.refresh() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            // Coming back from System Settings.
            notifications.refresh()
        }
    }

    @ViewBuilder
    private var detail: some View {
        switch selection {
        case .general:
            general
        case .notifications:
            notificationSettings
        case .updates:
            updatesAndData
        case .switching:
            SwitchingSettings(settings: settings, sessionMonitor: sessionMonitor)
        case .budget:
            BudgetSettings(settings: settings, budgetMode: budgetMode)
        case .sessions:
            SessionSettings(settings: settings, sessionMonitor: sessionMonitor)
        case .pi:
            if let piAccounts { PiSettings(accounts: piAccounts) }
        case .browser:
            BrowserSettings(connection: browserConnection)
        case .commandLine:
            CommandLineSettings(commandLine: commandLine)
        case .trustedMacs:
            SettingsGroup("Sharing") {
                SettingsLabel("Pair your Macs to share Claude automation tokens.",
                              "You choose which tokens to share. Your normal logins stay separate.")
                if delivery != nil {
                    Button("Lifeboat account & automatic delivery…") { showingDelivery = true }
                }
                Button("Manage trusted Macs…") { showingTrustedMacs = true }
            }
        }
    }

    @ViewBuilder
    private var general: some View {
        SettingsGroup("Startup & refresh") {
            SettingsToggle("Launch at login", isOn: $launchAtLogin)
                .onChange(of: launchAtLogin) { _, newValue in applyLaunchAtLogin(newValue) }
                .disabled(!LaunchAtLogin.isSupported)
            if let launchAtLoginMessage {
                StatusBanner(text: launchAtLoginMessage, systemImage: "exclamationmark.triangle.fill", color: DS.danger)
            }
            Divider()
            HStack {
                SettingsLabel("Refresh usage", "Every minute near a switch threshold.")
                Picker("Refresh usage", selection: $settings.refreshIntervalMinutes) {
                    ForEach(SettingsStore.refreshIntervalOptions, id: \.self) { minutes in
                        Text("Every \(minutes) minutes").tag(minutes)
                    }
                }
                .labelsHidden()
                .fixedSize()
            }
        }
        SettingsGroup("Menu bar preview") {
            HStack(spacing: DS.Spacing.md) {
                menuBarOption("Icon and usage", compact: false)
                menuBarOption("Icon only", compact: true)
            }
            Text("Click or hover over the lifeboat to see your usage in either view.")
                .font(.callout)
                .foregroundStyle(.secondary)
        }
        SettingsGroup("Account details") {
            SettingsToggle("Show organization names", isOn: $settings.showOrganizationNames)
            Divider()
            SettingsToggle("Draw usage curves in gauges", isOn: $settings.usageCurvesEnabled)
        }
    }

    private func menuBarOption(_ title: String, compact: Bool) -> some View {
        let selected = settings.compactMenuBarEnabled == compact
        let shape = RoundedRectangle(cornerRadius: DS.Radius.small, style: .continuous)
        return Button {
            settings.compactMenuBarEnabled = compact
        } label: {
            VStack(spacing: DS.Spacing.sm) {
                HStack(spacing: DS.Spacing.tight) {
                    Image(systemName: "lifepreserver.fill")
                        .font(.system(size: 16))
                        .foregroundStyle(DS.accent)
                    if !compact {
                        Text("CX  S  82%   W  61%")
                            .font(.caption.weight(.semibold).monospacedDigit())
                    }
                }
                .frame(maxWidth: .infinity, minHeight: 45)
                .background(selected ? DS.accent.opacity(0.08) : Color.primary.opacity(0.035), in: shape)
                .overlay(shape.strokeBorder(selected ? DS.accent : .clear, lineWidth: 2))
                HStack(spacing: DS.Spacing.xs) {
                    Image(systemName: selected ? "checkmark.circle.fill" : "circle")
                        .foregroundStyle(selected ? DS.accent : Color.secondary)
                    Text(title)
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(title)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    @ViewBuilder
    private var notificationSettings: some View {
        if let delivery = notifications.notice.delivery, delivery.needsAttention {
            NotificationSettingsWarning(delivery: delivery, openSystemSettings: notifications.openSystemSettings)
        }
        SettingsGroup("Usage alerts") {
            SettingsToggle("Warn when included usage nears its limit", isOn: $settings.usageAlertsEnabled)
            Divider()
            SettingsToggle(
                "Include the 5-hour session limit",
                detail: "Long sessions may trigger frequent alerts.",
                isOn: $settings.sessionWindowAlertsEnabled
            )
            Divider()
            SettingsToggle("Warn if usage is likely to hit a limit before reset", isOn: $settings.shortfallAlertsEnabled)
            Divider()
            SettingsToggle("Notify when quota is likely available again", isOn: $settings.resetAlertsEnabled)
        }
        SettingsGroup("Sessions & memory") {
            SettingsToggle(
                "Warn when memory is low",
                detail: "Lifeboat checks Claude Code, Codex and their tools, then points out the heaviest idle session. It never closes sessions.",
                isOn: $settings.memoryGuardAlertsEnabled
            )
            Divider()
            SettingsToggle("Warn before an idle session loses its prompt cache", isOn: $settings.cacheAlertsEnabled)
        }
        SettingsGroup("Summary") {
            SettingsToggle("Send a weekly usage summary", isOn: $settings.weeklyDigestEnabled)
        }
    }

    @ViewBuilder
    private var updatesAndData: some View {
        SettingsGroup("Software updates") {
            HStack {
                SettingsLabel("Limit Lifeboat \(AppInfo.version)",
                              updater.availableVersion.map { "Version \($0) is ready to install." })
                if updater.isEnabled {
                    Button(updater.availableVersion.map { "Install version \($0)…" } ?? "Check for Updates…") {
                        updater.checkForUpdates()
                    }
                    .disabled(!updater.canCheckForUpdates)
                }
            }
            if updater.isEnabled {
                Divider()
                SettingsToggle(
                    "Automatically check for updates",
                    isOn: Binding(
                        get: { updater.automaticallyChecksForUpdates },
                        set: updater.setAutomaticallyChecksForUpdates
                    )
                )
            } else {
                Label("Updates are disabled in development builds.", systemImage: "hammer")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
        }
        SettingsGroup("Local data") {
            HStack {
                SettingsLabel("Usage history", "The last 30 days for all accounts. The CSV includes account labels only, without emails or organizations.")
                Button("Export CSV…") { exportUsageHistory?() }
                    .disabled(exportUsageHistory == nil)
            }
            Divider()
            HStack {
                SettingsLabel("Troubleshooting", "App logs for a bug report. Accounts appear as internal IDs. Credentials, names and emails are excluded.")
                Button("Copy Diagnostics", action: copyDiagnostics)
            }
            if let diagnosticsMessage {
                StatusBanner(text: diagnosticsMessage, systemImage: "doc.on.clipboard", color: DS.accent)
            }
        }
    }

    private func copyDiagnostics() {
        Task {
            let message: String
            do {
                // Reading the log store can take a moment; keep it off the
                // main actor so the window stays responsive.
                let directory = applicationSupportDirectory
                await notifications.refreshNow()
                let delivery = notifications.notice.delivery
                let report = try await Task.detached(priority: .userInitiated) {
                    try DiagnosticsReport.generate(
                        applicationSupportDirectory: directory,
                        notificationDelivery: delivery
                    )
                }.value
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(report, forType: .string)
                message = "Diagnostics copied to the clipboard."
            } catch {
                message = "Could not read the app's logs: \(error.localizedDescription)"
            }
            withAnimation(reduceMotion ? nil : DS.Motion.quick) {
                diagnosticsMessage = message
            }
        }
    }

    private func applyLaunchAtLogin(_ enabled: Bool) {
        do {
            try LaunchAtLogin.set(enabled: enabled)
            withAnimation(reduceMotion ? nil : DS.Motion.quick) {
                launchAtLoginMessage = nil
            }
        } catch {
            launchAtLogin = LaunchAtLogin.isEnabled
            withAnimation(reduceMotion ? nil : DS.Motion.quick) {
                launchAtLoginMessage = "Could not update the login item: \(error.localizedDescription)"
            }
        }
    }
}
