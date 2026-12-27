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
            let visibleHeight = NSScreen.main?.visibleFrame.height ?? 800
            let defaultHeight = min(760, visibleHeight - 80)
            window.setContentSize(NSSize(width: 520, height: defaultHeight))
            window.contentMinSize = NSSize(width: 460, height: 360)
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

    var body: some View {
        ZStack {
            CalmWindowBackground()

            VStack(alignment: .leading, spacing: 0) {
                VStack(alignment: .leading, spacing: DS.Spacing.xs) {
                    Label("Limit Lifeboat", systemImage: "gauge.with.dots.needle.67percent")
                        .font(.title2.weight(.semibold))
                        .symbolRenderingMode(.hierarchical)
                        .foregroundStyle(.primary, .tint)
                    Text("Choose how usage is refreshed, shown, and acted on.")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
                .padding(.horizontal, DS.Spacing.xl)
                .padding(.top, DS.Spacing.xl)
                .padding(.bottom, DS.Spacing.sm)

                Form {
                    if sharingVault != nil {
                        Section("Trusted Macs") {
                            if delivery != nil {
                                Button { showingDelivery = true } label: {
                                    Label("Lifeboat account & automatic delivery…", systemImage: "person.badge.key")
                                }
                            }
                            Button {
                                showingTrustedMacs = true
                            } label: {
                                Label("Manage trusted Macs…", systemImage: "laptopcomputer")
                            }
                            Text("Pair your own Macs and choose which Claude automation tokens to share. Your normal logins stay separate.")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                    Section("General") {
                        Picker("Refresh usage every", selection: $settings.refreshIntervalMinutes) {
                            ForEach(SettingsStore.refreshIntervalOptions, id: \.self) { minutes in
                                Text("\(minutes) minutes").tag(minutes)
                            }
                        }
                        Label(
                            "Near a switch threshold, usage refreshes every minute.",
                            systemImage: "info.circle"
                        )
                        .font(.caption)
                        .foregroundStyle(.secondary)

                        Toggle("Launch at login", isOn: $launchAtLogin)
                            .onChange(of: launchAtLogin) { _, newValue in
                                applyLaunchAtLogin(newValue)
                            }
                            .disabled(!LaunchAtLogin.isSupported)
                        if let launchAtLoginMessage {
                            StatusBanner(
                                text: launchAtLoginMessage,
                                systemImage: "exclamationmark.triangle.fill",
                                color: DS.danger
                            )
                            .transition(.opacity.combined(with: .move(edge: .top)))
                        }
                    }

                    Section("Appearance") {
                        Toggle("Show organization names", isOn: $settings.showOrganizationNames)
                        Toggle("Draw usage curves in the gauges", isOn: $settings.usageCurvesEnabled)
                        Toggle(
                            "Show only the lifeboat icon in the menu bar",
                            isOn: $settings.compactMenuBarEnabled
                        )
                        Label(
                            "Usage details remain available when you click or point to the icon.",
                            systemImage: "info.circle"
                        )
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    }

                    Section("Notifications") {
                        if let delivery = notifications.notice.delivery, delivery.needsAttention {
                            NotificationSettingsWarning(
                                delivery: delivery,
                                openSystemSettings: { notifications.openSystemSettings() }
                            )
                        }
                        Toggle("Warn when included usage nears its limit", isOn: $settings.usageAlertsEnabled)
                        Toggle("Alert when an account's quota is likely back", isOn: $settings.resetAlertsEnabled)
                        Toggle("Also alert for the short session window (~5h)", isOn: $settings.sessionWindowAlertsEnabled)
                        Toggle("Send a weekly usage summary", isOn: $settings.weeklyDigestEnabled)
                        Label(
                            "Session alerts can be chatty during heavy use — every long working session burns that window down.",
                            systemImage: "info.circle"
                        )
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    }

                    Section("Switching") {
                        Toggle("Switch CLI automatically near limits", isOn: $settings.autoSwitchEnabled)
                        Label(
                            "Switches at 5% session remaining or 1% weekly remaining. Chooses the first eligible saved account in your priority order; the target must have at least 30% remaining and 20 percentage points more headroom.",
                            systemImage: "info.circle"
                        )
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    }

                    if let piAccounts { PiAccountsSection(accounts: piAccounts) }

                    Section("Claude in Chrome") {
                        LabeledContent("Browser login") {
                            HStack {
                                Text(browserConnection.signedInAs ?? "Not signed in")
                                    .foregroundStyle(.secondary)
                                Button(browserConnection.signedInAs == nil ? "Sign In…" : "Sign In Again…") {
                                    browserConnection.signIn()
                                }
                            }
                        }
                        Toggle("Stay connected when switching Claude accounts", isOn: Binding(
                            get: { browserConnection.status == .installed },
                            set: { browserConnection.setEnabled($0) }
                        ))
                        .disabled({
                            if browserConnection.isWorking { return true }
                            if case .other = browserConnection.status { return true }
                            return browserConnection.signedInAs == nil && browserConnection.status != .installed
                        }())
                        Label(
                            "Keeps the connection signed in to the account and organization you use in the Chrome extension while you switch Claude Code accounts.",
                            systemImage: "info.circle"
                        )
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        if browserConnection.status == .needsRepair {
                            Label(
                                "Turn this on to repair the existing browser server and reconnect it to your saved browser login.",
                                systemImage: "wrench"
                            )
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        }
                        Label(
                            "Adds a \"\(ClaudeBrowserConnection.serverName)\" MCP server and turns off the built-in connection, so tools become mcp__browser__*; update any rules or instructions that name mcp__claude-in-chrome. The extension can ask you to allow a site even in bypass-permissions mode. This uses an undocumented Claude Code option, so a Claude Code update can break it. New sessions pick this up.",
                            systemImage: "info.circle"
                        )
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        if browserConnection.status == .installed {
                            HStack {
                                Button("Check Connection") { browserConnection.checkConnection() }
                                    .disabled(browserConnection.isWorking)
                                if browserConnection.isWorking {
                                    ProgressView().controlSize(.small)
                                }
                            }
                        }
                        if let health = browserConnection.health {
                            switch health {
                            case .connected(let browsers):
                                Label(
                                    browsers == 1 ? "Connected to 1 browser." : "Connected to \(browsers) browsers.",
                                    systemImage: "checkmark.circle"
                                )
                                .font(.caption)
                                .foregroundStyle(.secondary)
                            case .noBrowser:
                                StatusBanner(
                                    text: "No browser found. Open the Claude extension in Chrome and check that its account and organization match the Browser login above.",
                                    systemImage: "exclamationmark.triangle.fill",
                                    color: DS.danger
                                )
                            case .unavailable:
                                StatusBanner(
                                    text: "The connection didn't start. A Claude Code update may have changed it; turn this off to go back to the built-in connection.",
                                    systemImage: "exclamationmark.triangle.fill",
                                    color: DS.danger
                                )
                            }
                        }
                        if case .other(let command) = browserConnection.status {
                            Label(
                                "The name \"\(ClaudeBrowserConnection.serverName)\" is already in use (\(command)). Rename that server to enable this setting.",
                                systemImage: "info.circle"
                            )
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        }
                        if let error = browserConnection.error {
                            StatusBanner(
                                text: error,
                                systemImage: "exclamationmark.triangle.fill",
                                color: DS.danger
                            )
                        }
                    }
                    .onAppear { browserConnection.refresh() }
                    .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
                        browserConnection.refresh()
                    }

                    Section("Budget Mode") {
                        Picker("Claude Code", selection: Binding(
                            get: { budgetMode.status.mode },
                            set: { budgetMode.apply($0) }
                        )) {
                            ForEach(BudgetMode.allCases) { mode in
                                Text(mode.displayName).tag(mode)
                            }
                        }
                        .pickerStyle(.segmented)
                        Text(budgetMode.status.mode.summary)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        if case .modified(let mode) = budgetMode.status {
                            // The picker already shows this mode, so selecting
                            // it again would never fire; reapplying needs its
                            // own control.
                            HStack(alignment: .firstTextBaseline) {
                                Label(
                                    "Some \(mode.displayName) settings were changed in Claude Code since. Switching to Quality keeps your changes.",
                                    systemImage: "pencil.circle"
                                )
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                Spacer()
                                Button("Reapply \(mode.displayName)") {
                                    budgetMode.apply(mode)
                                }
                                .controlSize(.small)
                            }
                        }
                        Toggle("Suggest a cheaper mode when no account is left to switch to", isOn: $settings.budgetSuggestionsEnabled)
                        Label(
                            "Writes to ~/.claude/settings.json and restores your previous values when you go back to Quality. Applies to new sessions: changing model or effort mid-session re-reads the whole conversation uncached.",
                            systemImage: "info.circle"
                        )
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        if let error = budgetMode.error {
                            StatusBanner(
                                text: error,
                                systemImage: "exclamationmark.triangle.fill",
                                color: DS.danger
                            )
                            if budgetMode.canForgetRecord {
                                HStack {
                                    Text(budgetMode.recordPath)
                                        .font(.caption2)
                                        .foregroundStyle(.tertiary)
                                        .truncationMode(.middle)
                                        .lineLimit(1)
                                    Spacer()
                                    Button("Forget Saved Record") {
                                        budgetMode.forgetRecord()
                                    }
                                    .controlSize(.small)
                                }
                            }
                        }
                    }
                    .onAppear { budgetMode.reload() }

                    Section("Sessions & Memory") {
                        Toggle("Warn when memory is too tight for more agent sessions", isOn: $settings.memoryGuardAlertsEnabled)
                        Toggle("Warn when an idle session is about to lose its prompt cache", isOn: $settings.cacheAlertsEnabled)
                        Label(
                            "Watches running Claude Code and Codex sessions, including the tools and servers they start. Warns when macOS reports memory pressure or free memory drops low, and points to the heaviest idle session. Sessions are never closed automatically.",
                            systemImage: "info.circle"
                        )
                        .font(.caption)
                        .foregroundStyle(.secondary)

                        Toggle("Hold new Claude Code sessions while memory is critical", isOn: Binding(
                            get: { sessionMonitor.isPromptHookInstalled },
                            set: { sessionMonitor.setPromptHookInstalled($0) }
                        ))
                        Label(
                            "Adds a hook to ~/.claude/settings.json that pauses the first prompt of a new session while memory is critical — at most once an hour; after that, prompts go through. Running and resumed sessions are never held, and the hook does nothing while Limit Lifeboat is not running. Set LIMIT_LIFEBOAT_MEMORY_GUARD=off for orchestrators that should never be held.",
                            systemImage: "info.circle"
                        )
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        Toggle("Hold new Codex sessions too", isOn: Binding(
                            get: { sessionMonitor.isCodexPromptHookInstalled },
                            set: { sessionMonitor.setCodexPromptHookInstalled($0) }
                        ))
                        Label(
                            "Adds the same hook to ~/.codex/hooks.json and approves it in Codex for you, the way Codex's /hooks screen would. Only this hook is approved; your other Codex hooks are left as they are. Codex's /review starts like a new session, so it can be the one prompt held.",
                            systemImage: "info.circle"
                        )
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        Toggle("Show a memory graph in the menu bar and popover", isOn: $settings.memoryGraphEnabled)
                        Label(
                            "Memory used over the last 30 minutes. Turns orange or red with Memory Guard.",
                            systemImage: "info.circle"
                        )
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        if sessionMonitor.isCodexPromptHookInstalled {
                            switch sessionMonitor.codexHookApproval {
                            case .trusted:
                                Label("Approved in Codex.", systemImage: "checkmark.circle")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            case .needsApproval:
                                HStack {
                                    Label("Not approved in Codex yet. Codex asks about it when it next starts.", systemImage: "exclamationmark.circle")
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                    Button("Approve now") { sessionMonitor.approveCodexHookNow() }
                                        .controlSize(.small)
                                }
                            case .blockedByPolicy:
                                Label("Your Codex setup is managed by a policy, so approve the hook in Codex with /hooks (or ask your admin).", systemImage: "lock")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            case .disabledInCodex:
                                Label("Turned off in Codex's /hooks, so Codex won't run it.", systemImage: "minus.circle")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            case .notFound, nil:
                                EmptyView()
                            }
                        }
                        if let error = sessionMonitor.codexPromptHookError {
                            StatusBanner(
                                text: error,
                                systemImage: "exclamationmark.triangle.fill",
                                color: DS.danger
                            )
                        }
                        if let error = sessionMonitor.promptHookError {
                            StatusBanner(
                                text: error,
                                systemImage: "exclamationmark.triangle.fill",
                                color: DS.danger
                            )
                        }
                    }

                    Section("Quota Runway") {
                        Toggle("Warn when a limit will run dry well before it resets", isOn: $settings.shortfallAlertsEnabled)
                        Toggle("Park unstarred sessions automatically", isOn: $settings.autoProtectEnabled)
                        Label(
                            "When sessions are using quota faster than it lasts, Limit Lifeboat offers to park the least recently active ones so the rest finish before the reset. Star a session's project in the menu to keep it running. A parked Claude Code session stops at its next tool call and continues when you resume it or the limit resets. Codex sessions are shown but can't be parked. Set LIMIT_LIFEBOAT_PARK=off for sessions that must never be parked.",
                            systemImage: "info.circle"
                        )
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        if sessionMonitor.isParkHookInstalled {
                            LabeledContent("Claude Code park hook") {
                                Button("Remove") {
                                    // Auto-protect would only put it back.
                                    settings.autoProtectEnabled = false
                                    sessionMonitor.uninstallParkHook()
                                }
                            }
                        }
                        if let error = sessionMonitor.parkError {
                            StatusBanner(
                                text: error,
                                systemImage: "exclamationmark.triangle.fill",
                                color: DS.danger
                            )
                        }
                    }

                    if commandLine.bundledTool != nil {
                        Section("Command Line & Status Line") {
                            Toggle("Install the limit-lifeboat command", isOn: Binding(
                                get: { commandLine.toolStatus == .installed },
                                set: { commandLine.setToolInstalled($0) }
                            ))
                            .disabled(commandLine.toolStatus == .occupied)
                            Label(
                                commandLine.toolStatus == .occupied
                                    ? "\(commandLine.linkPath) already exists and isn't Limit Lifeboat's, so it's left alone."
                                    : "Links the bundled command to \(commandLine.linkPath), for shell prompts, tmux and scripts. It updates with the app.",
                                systemImage: "info.circle"
                            )
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            Toggle("Show usage in Claude Code's status line", isOn: Binding(
                                get: { commandLine.statusLineStatus == .installed },
                                set: { commandLine.setStatusLineInstalled($0) }
                            ))
                            .disabled({
                                if commandLine.toolStatus == .occupied { return true }
                                if case .other = commandLine.statusLineStatus { return true }
                                return false
                            }())
                            if case .other(let command) = commandLine.statusLineStatus {
                                Label(
                                    "Claude Code already has a status line (\(command)), so it's left alone. Add `limit-lifeboat statusline` to it yourself to show usage there.",
                                    systemImage: "info.circle"
                                )
                                .font(.caption)
                                .foregroundStyle(.secondary)
                            } else {
                                Label(
                                    "Sets statusLine in ~/.claude/settings.json: active accounts' usage and, inside Claude Code, the session's prompt cache (\"cache 42m\" left). New Claude Code sessions pick it up.",
                                    systemImage: "info.circle"
                                )
                                .font(.caption)
                                .foregroundStyle(.secondary)
                            }
                            if let error = commandLine.error {
                                StatusBanner(
                                    text: error,
                                    systemImage: "exclamationmark.triangle.fill",
                                    color: DS.danger
                                )
                            }
                        }
                        .onAppear { commandLine.refresh() }
                    }

                    Section("Updates") {
                        LabeledContent("Version", value: AppInfo.version)
                        if updater.isEnabled {
                            Toggle(
                                "Automatically check for updates",
                                isOn: Binding(
                                    get: { updater.automaticallyChecksForUpdates },
                                    set: { updater.setAutomaticallyChecksForUpdates($0) }
                                )
                            )
                            if let version = updater.availableVersion {
                                Label(
                                    "Version \(version) is ready to install.",
                                    systemImage: "arrow.down.circle.fill"
                                )
                                .foregroundStyle(DS.accent)
                            }
                            Button(
                                updater.availableVersion.map { "Install version \($0)…" }
                                    ?? "Check for Updates…"
                            ) {
                                updater.checkForUpdates()
                            }
                            .disabled(!updater.canCheckForUpdates)
                        } else {
                            Label(
                                "Updates are disabled in development builds.",
                                systemImage: "hammer"
                            )
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        }
                    }

                    Section("History") {
                        Button("Export Usage History as CSV…") {
                            exportUsageHistory?()
                        }
                        .disabled(exportUsageHistory == nil)
                        Label(
                            "Every account's usage readings from the last 30 days. The export names accounts by their labels only — never emails or organizations.",
                            systemImage: "info.circle"
                        )
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    }

                    Section("Troubleshooting") {
                        Button("Copy Diagnostics") {
                            copyDiagnostics()
                        }
                        Label(
                            "Copies this session's app logs for a bug report. Logs identify accounts by internal IDs only — never credentials, emails, or account names.",
                            systemImage: "info.circle"
                        )
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        if let diagnosticsMessage {
                            StatusBanner(
                                text: diagnosticsMessage,
                                systemImage: "doc.on.clipboard",
                                color: DS.accent
                            )
                            .transition(.opacity.combined(with: .move(edge: .top)))
                        }
                    }
                }
                .formStyle(.grouped)
                .scrollContentBackground(.hidden)
            }
        }
        .frame(minWidth: 460, idealWidth: 520, minHeight: 360)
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
