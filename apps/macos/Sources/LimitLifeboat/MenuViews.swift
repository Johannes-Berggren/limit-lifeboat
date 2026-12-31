import Combine
import LimitLifeboatCore
import LimitLifeboatAppWorkflows
import SwiftUI

private struct ConnectionCardID: Hashable {
    let provider: Provider
}

struct MenuRootView: View {
    @ObservedObject var state: AppState
    @ObservedObject var macSource: MacMenuSource
    @ObservedObject var settings: SettingsStore
    @ObservedObject var updater: AppUpdater
    @ObservedObject var sessions: SessionMonitor
    @ObservedObject var notifications: NotificationPermissionModel
    @State private var expandedAccounts: [Provider: UUID] = [:]
    @State private var sessionPolicyNow = Date()
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    // Stored, not built in `body`: a publisher created during a body
    // evaluation is resubscribed on every re-render, which restarts the
    // 60 s countdown and can keep it from ever firing.
    private let sessionTicker = Timer.publish(every: 60, on: .main, in: .common).autoconnect()

    var body: some View {
        ZStack {
            CalmWindowBackground()
            if macSource.remote {
                MacMenuView(source: macSource, quit: { state.quit() })
            } else {
                localAccounts
            }
        }
        .frame(width: DS.Popover.width, height: DS.Popover.height)
        .tint(DS.accent)
    }

    private var localAccounts: some View {
        VStack(alignment: .leading, spacing: 0) {
            header

            ScrollViewReader { scroller in
                ScrollView {
                    VStack(alignment: .leading, spacing: DS.Spacing.xl) {
                        if let shortfall = state.shortfall {
                            shortfallBanner(shortfall)
                                .transition(.opacity.combined(with: .move(edge: .top)))
                        }
                        if notifications.notice.showsInMenu, let delivery = notifications.notice.delivery {
                            NotificationNoticeView(
                                delivery: delivery,
                                openSystemSettings: { notifications.openSystemSettings() },
                                dismiss: { notifications.dismissNotice() }
                            )
                            .transition(.opacity.combined(with: .move(edge: .top)))
                        }
                        // Tight memory is urgent enough to lead; otherwise the
                        // session list trails the accounts it is secondary to.
                        if sessions.assessment.isActionable {
                            memoryTrendStrip
                            SessionsSectionView(monitor: sessions)
                        }
                        providerSection(.claude)
                        providerSection(.codex)
                        if !sessions.assessment.isActionable {
                            // The graph stays even with no sessions to list.
                            memoryTrendStrip
                            if !sessions.rows.isEmpty {
                                SessionsSectionView(monitor: sessions)
                            }
                        }
                    }
                    .padding(.horizontal, DS.Spacing.xl)
                    .padding(.vertical, DS.Spacing.md)
                }
                // The card is above the accounts, so a Renew further
                // down the list would otherwise change nothing in view.
                .onChange(of: state.connectionProgress) { old, new in
                    guard let provider = Provider.allCases.first(where: {
                        new[$0]?.stage != old[$0]?.stage && new[$0]?.stage.needsAttention == true
                    }) else { return }
                    withAnimation(reduceMotion ? nil : DS.Motion.standard) {
                        scroller.scrollTo(ConnectionCardID(provider: provider), anchor: .top)
                    }
                }
            }

            footer
        }
        .animation(reduceMotion ? nil : DS.Motion.standard, value: state.shortfall)
        .animation(reduceMotion ? nil : DS.Motion.standard, value: notifications.notice)
        .onAppear { sessionPolicyNow = Date() }
        .onReceive(sessionTicker) { sessionPolicyNow = $0 }
    }

    private func shortfallBanner(_ shortfall: QuotaShortfall) -> some View {
        let target = state.switchAdvice[shortfall.provider]?.bestCandidateID
            .flatMap { id in state.profiles.first { $0.id == id } }
        return ShortfallBannerView(
            shortfall: shortfall,
            switchTargetLabel: target?.label,
            isSwitching: state.switchTargets[shortfall.provider] != nil,
            park: { state.parkSuggestedSessions() },
            switchAccount: {
                guard let target else { return }
                Task { await state.switchCLI(to: target) }
            },
            resumeAll: { sessions.resumeAll() }
        )
    }

    @ViewBuilder
    private var memoryTrendStrip: some View {
        if settings.memoryGraphEnabled {
            MemoryTrendStripView(monitor: sessions)
        }
    }

    private var header: some View {
        HStack(alignment: .center, spacing: DS.Spacing.md) {
            ZStack {
                Circle()
                    .fill(DS.accent.opacity(0.11))
                Image(systemName: "lifepreserver.fill")
                    .font(.system(size: 17, weight: .semibold))
                    .foregroundStyle(DS.accent)
                    .symbolRenderingMode(.hierarchical)
            }
            .frame(width: 34, height: 34)
            .accessibilityHidden(true)

            TimelineView(.periodic(from: .now, by: 30)) { context in
                VStack(alignment: .leading, spacing: 1) {
                    Text(ApplicationVariant.current.displayName)
                        .font(.system(size: 17, weight: .semibold))
                    Text("This Mac · \(headerDetail(now: context.date))")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .contentTransition(.opacity)
                        .lineLimit(1)
                }
            }

            Spacer()

            if MacUsageReader.installed != nil {
                Button {
                    macSource.showRemote()
                } label: {
                    Label("Mac usage", systemImage: "desktopcomputer")
                        .font(.caption.weight(.medium))
                }
                .buttonStyle(.borderless)
                .help("View saved usage on a Mac connected to bb")
            }

            if let version = updater.availableVersion {
                Button {
                    updater.checkForUpdates()
                } label: {
                    Label("Update", systemImage: "arrow.down.circle.fill")
                        .font(.caption.weight(.medium))
                }
                .buttonStyle(.borderless)
                .foregroundStyle(DS.accent)
                .help("Install Limit Lifeboat \(version)")
                .transition(.opacity.combined(with: .scale(scale: 0.96)))
            }

            Button {
                Task { await state.refreshAll() }
            } label: {
                Group {
                    if state.isRefreshing {
                        ProgressView()
                            .controlSize(.small)
                    } else {
                        Image(systemName: "arrow.clockwise")
                            .foregroundStyle(.secondary)
                    }
                }
                .frame(width: 26, height: 26)
                .contentShape(Rectangle())
            }
            .buttonStyle(.borderless)
            .help("Refresh usage (⌘R)")
            .accessibilityLabel("Refresh usage")
            .keyboardShortcut("r", modifiers: .command)
            .disabled(state.isRefreshing)
        }
        .padding(.horizontal, DS.Spacing.xl)
        .padding(.top, DS.Spacing.lg)
        .padding(.bottom, DS.Spacing.sm)
        .animation(reduceMotion ? nil : DS.Motion.quick, value: state.isRefreshing)
        .animation(reduceMotion ? nil : DS.Motion.quick, value: updater.availableVersion)
    }

    private var footer: some View {
        HStack(spacing: DS.Spacing.sm) {
            Group {
                if state.statusMessage.isEmpty {
                    Text("Usage data updates automatically.")
                } else {
                    Label(state.statusMessage, systemImage: "info.circle")
                }
            }
            .font(.caption)
            .foregroundStyle(.secondary)
            .lineLimit(2)
            .contentTransition(.opacity)

            Spacer(minLength: DS.Spacing.md)

            Menu {
                if state.hasNondurableDevelopmentSignature {
                    Label(
                        "Ad-hoc build: Keychain approval is not durable",
                        systemImage: "exclamationmark.triangle"
                    )
                    Divider()
                }
                if let diagnostic = state.claudeKeychainAuthorizationDiagnostic {
                    Label(diagnostic, systemImage: "exclamationmark.triangle")
                    Divider()
                }
                if state.canAuthorizeClaudeKeychain {
                    Button("Authorize Claude Keychain Access…") {
                        Task { await state.authorizeClaudeKeychainAccess() }
                    }
                    .disabled(state.isAuthorizingClaudeKeychain)
                }
            } label: {
                Image(systemName: state.shouldHighlightClaudeKeychainAuthorization ? "exclamationmark.circle" : "ellipsis.circle")
                    .frame(width: 20, height: 20)
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .fixedSize()
            .foregroundStyle(state.shouldHighlightClaudeKeychainAuthorization ? AnyShapeStyle(Color.orange) : AnyShapeStyle(.secondary))
            .help(state.claudeKeychainAuthorizationDiagnostic != nil
                ? "Claude Keychain state needs attention"
                : (state.shouldHighlightClaudeKeychainAuthorization
                    ? "Claude’s shared security helper needs one explicit Always Allow authorization"
                    : "More actions"))

            Button {
                state.openSettings()
            } label: {
                Image(systemName: "gearshape")
                    .frame(width: 20, height: 20)
            }
            .buttonStyle(.borderless)
            .help("Settings (⌘,)")
            .keyboardShortcut(",", modifiers: .command)

            Button("Quit") {
                state.quit()
            }
            .buttonStyle(.borderless)
            .keyboardShortcut("q")
        }
        .padding(.horizontal, DS.Spacing.xl)
        .padding(.vertical, DS.Spacing.md)
        .background(.bar)
        .animation(reduceMotion ? nil : DS.Motion.quick, value: state.statusMessage)
    }

    private func headerDetail(now: Date) -> String {
        if let stage = state.refreshStage {
            return stage
        }
        let latest = state.snapshots.values.map(\.lastRefreshed).max()
        guard let latest else {
            return "Not refreshed yet"
        }
        if abs(now.timeIntervalSince(latest)) < 30 {
            return "Latest reading just now"
        }
        return "Latest reading \(latest.formatted(.relative(presentation: .named, unitsStyle: .wide)))"
    }

    private func expansionBinding(for profile: AccountProfile) -> Binding<Bool> {
        Binding(
            get: { expandedAccounts[profile.provider] == profile.id },
            set: { isExpanded in
                if isExpanded {
                    expandedAccounts[profile.provider] = profile.id
                } else if expandedAccounts[profile.provider] == profile.id {
                    expandedAccounts[profile.provider] = nil
                }
            }
        )
    }

    private func providerSection(_ provider: Provider) -> some View {
        let providerProfiles = state.profiles.filter { $0.provider == provider }
        let activeSnapshot = providerProfiles.first(where: \.isActiveCLI).flatMap {
            state.currentMenuSnapshot(for: $0, now: sessionPolicyNow)?.currentMenuReading(asOf: sessionPolicyNow)
        }
        let activeAtRisk = activeSnapshot.map { $0.riskLevel == .warning || $0.riskLevel == .depleted } ?? false
        let cachedAdvisedID = activeAtRisk ? state.switchAdvice[provider]?.bestCandidateID : nil
        let advisedID = cachedAdvisedID.flatMap { candidateID in
            providerProfiles.first(where: { $0.id == candidateID }).flatMap { candidate in
                state.accountSessionEvaluation(
                    for: candidate,
                    now: sessionPolicyNow
                ).manualSwitchEligibility.isEligible ? candidateID : nil
            }
        }
        let profiles = AccountProfileOrdering.activeThenRecommended(
            providerProfiles,
            recommendedID: advisedID
        )
        let activeProfile = profiles.first(where: \.isActiveCLI)

        return VStack(alignment: .leading, spacing: DS.Spacing.md) {
            HStack {
                ProviderLabel(text: provider.displayName, provider: provider)
                    .font(.system(size: 14, weight: .semibold))

                Text("\(profiles.count) \(profiles.count == 1 ? "account" : "accounts")")
                    .font(.caption)
                    .foregroundStyle(.tertiary)

                Spacer()

                if !profiles.isEmpty {
                    Button {
                        state.addProfile(provider: provider)
                    } label: {
                        Image(systemName: "plus")
                            .frame(width: 20, height: 20)
                    }
                    .buttonStyle(.borderless)
                    .help("Add a \(provider.displayName) account")
                }
            }

            if let progress = state.connectionProgress[provider] {
                ConnectionProgressView(
                    provider: provider,
                    progress: progress,
                    retryLogin: {
                        guard let profile = state.profiles.first(where: { $0.id == progress.profileID }) else { return }
                        state.beginCLILogin(for: profile, activateAfterLogin: progress.activateAfterLogin)
                    },
                    refresh: { Task { await state.refreshAll() } },
                    authorize: { Task { await state.authorizeClaudeKeychainAccess() } },
                    dismiss: { state.dismissConnectionProgress(for: provider) }
                )
                .id(ConnectionCardID(provider: provider))
            }
            if let receipt = state.switchReceipts[provider] {
                SwitchReceiptView(
                    receipt: receipt,
                    isChecking: state.recheckingSwitchProviders.contains(provider),
                    copyRestartCommand: { state.copyCodexRestartCommand() },
                    recheck: { Task { await state.recheckSwitchReceipt(for: provider) } },
                    dismiss: { state.dismissSwitchReceipt(for: provider) }
                )
                .id(receipt.id)
            }

            if profiles.isEmpty {
                emptyProviderCard(provider)
            } else {
                ForEach(Array(profiles.enumerated()), id: \.element.id) { index, profile in
                    let storedStatus = state.storedSnapshotStatus(for: profile)
                    let handoffEligibility = state.accountSessionEvaluation(
                        for: profile,
                        now: sessionPolicyNow
                    ).manualSwitchEligibility

                    let isSwitchTarget = state.switchTargets[provider] == profile.id
                    let showsHandoff = index == 1 && activeProfile != nil
                        && profile.id == advisedID && handoffEligibility.isEligible

                    if showsHandoff, let activeProfile {
                        SwitchHandoffButton(
                            from: activeProfile,
                            to: profile,
                            reason: state.switchAdvice[provider]?.reason,
                            manualSwitchEligibility: handoffEligibility,
                            isSwitching: isSwitchTarget,
                            isBlocked: state.switchTargets[provider] != nil,
                            action: { await state.switchCLI(to: profile) }
                        )
                    }

                    AccountRowView(
                        profile: profile,
                        snapshot: state.snapshots[profile.id],
                        hasStoredSnapshot: storedStatus == .present,
                        storedCredentialAvailability: state.storedCredentialAvailability(
                            for: profile
                        ),
                        sharesActiveCredentialChain: state.sharesActiveClaudeCredentialChain(for: profile),
                        refreshState: state.refreshStates[profile.id] ?? .idle,
                        codexResetState: state.codexResetStates[profile.id] ?? .idle,
                        loginExpiresAt: state.loginExpiresAt(for: profile),
                        estimates: state.burnRateEstimates[profile.id] ?? [:],
                        windowReadings: settings.usageCurvesEnabled
                            ? state.windowReadings[profile.id] ?? [:]
                            : [:],
                        adviceReason: advisedID == profile.id ? state.switchAdvice[provider]?.reason : nil,
                        showOrganizationName: settings.showOrganizationNames,
                        // Rank comes from repository order (providerProfiles),
                        // not the active-first display order of this loop.
                        priorityIndex: providerProfiles.firstIndex(where: { $0.id == profile.id }) ?? 0,
                        priorityCount: providerProfiles.count,
                        // The button between the cards already shows it.
                        showsSwitchProgress: isSwitchTarget && !showsHandoff,
                        isSwitchBlocked: state.switchTargets[provider] != nil,
                        isExpanded: expansionBinding(for: profile),
                        historyRecords: { state.historyRecords(for: profile) },
                        switchCLI: {
                            Task { await state.switchCLI(to: profile) }
                        },
                        openDashboard: { state.openDashboard(for: profile) },
                        beginCLILogin: { state.beginCLILogin(for: profile, activateAfterLogin: true) },
                        beginCLILoginWithoutSwitching: { state.beginCLILogin(for: profile, activateAfterLogin: false) },
                        captureCLI: { state.captureCLISnapshot(for: profile) },
                        useCodexReset: { state.confirmAndUseCodexRateLimitReset(for: profile) },
                        setAutoUseCodexResets: {
                            state.setAutoUseCodexRateLimitResets(for: profile.id, enabled: $0)
                        },
                        movePriorityUp: { state.moveProfilePriority(profile.id, up: true) },
                        movePriorityDown: { state.moveProfilePriority(profile.id, up: false) },
                        rename: { state.renameProfile(profile.id, to: $0) },
                        remove: { state.removeProfile(profile.id) },
                        retry: { state.retryRefresh(for: profile) },
                        authorizeCredentials: { source in
                            Task {
                                switch source {
                                case .claudeCode:
                                    _ = await state.authorizeClaudeKeychainAccess()
                                case .savedAccount:
                                    _ = await state.authorizeStoredCredentialAccess(for: profile)
                                }
                            }
                        }
                    )
                }
            }
        }
        .animation(reduceMotion ? nil : DS.Motion.standard, value: profiles.map(\.id))
    }

    private func emptyProviderCard(_ provider: Provider) -> some View {
        HStack(spacing: DS.Spacing.md) {
            Image(systemName: "person.crop.circle.badge.plus")
                .font(.system(size: 18))
                .foregroundStyle(.secondary)

            VStack(alignment: .leading, spacing: 2) {
                Text("No accounts connected")
                    .font(.system(size: 13, weight: .medium))
                Text("Connect through Terminal to start tracking usage.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Spacer()

            Button {
                state.connectAccount(provider: provider)
            } label: {
                Text("Connect")
            }
            .compactGlassButton()
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(DS.Spacing.cardPadding)
        .cardSurface()
        .help("Runs \(provider.loginCommand) in Terminal")
    }
}

private struct SwitchHandoffButton: View {
    let from: AccountProfile
    let to: AccountProfile
    let reason: String?
    let manualSwitchEligibility: AccountSwitchEligibility
    let isSwitching: Bool
    /// A switch to any account of this provider is under way.
    let isBlocked: Bool
    let action: () async -> Bool

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        HStack(spacing: DS.Spacing.sm) {
            Rectangle()
                .fill(Color.primary.opacity(0.08))
                .frame(height: 1)

            Button {
                Task { _ = await action() }
            } label: {
                HStack(spacing: DS.Spacing.tight) {
                    if isSwitching {
                        ProgressView()
                            .controlSize(.small)
                    } else {
                        Image(systemName: "arrow.down")
                            .font(.system(size: 11, weight: .semibold))
                    }
                    Text(isSwitching ? "Switching…" : "Switch to \(to.label)")
                        .font(.caption.weight(.medium))
                        .lineLimit(1)
                }
                .foregroundStyle(DS.accent)
                .padding(.horizontal, DS.Spacing.md)
                .padding(.vertical, DS.Spacing.tight)
                .background(DS.accent.opacity(0.08), in: Capsule())
                .overlay {
                    Capsule().strokeBorder(DS.accent.opacity(0.16), lineWidth: 0.5)
                }
            }
            .buttonStyle(.plain)
            .disabled(isBlocked || !manualSwitchEligibility.isEligible)
            .help(
                manualSwitchEligibility.blockerReason
                    ?? reason
                    ?? "Switch the CLI from \(from.label) to \(to.label)"
            )
            .accessibilityLabel("Switch \(from.provider.displayName) CLI from \(from.label) to \(to.label)")

            Rectangle()
                .fill(Color.primary.opacity(0.08))
                .frame(height: 1)
        }
        .padding(.vertical, -2)
        .transition(.opacity.combined(with: .scale(scale: 0.97)))
        .animation(reduceMotion ? nil : DS.Motion.standard, value: isSwitching)
    }
}

struct AccountRowView: View {
    let profile: AccountProfile
    let snapshot: UsageSnapshot?
    let hasStoredSnapshot: Bool
    var storedCredentialAvailability: StoredCredentialAvailability? = nil
    var sharesActiveCredentialChain = false
    var refreshState: AccountRefreshState = .idle
    var codexResetState: CodexResetRedemptionState = .idle
    var loginExpiresAt: Date? = nil
    let estimates: [String: BurnRateEstimate]
    /// Stored readings per window; empty draws the plain fill bars.
    var windowReadings: [String: [BurnRateEstimator.Reading]] = [:]
    /// Non-nil exactly when this account is the advised switch target.
    var adviceReason: String? = nil
    var showOrganizationName: Bool = true
    /// Position in the provider's switch-priority order (0 = switched to
    /// first) and the provider's account count; the badge and reorder actions
    /// only appear when there is more than one account to order.
    var priorityIndex: Int = 0
    var priorityCount: Int = 1
    /// A switch to this account was asked for and has not finished.
    var showsSwitchProgress = false
    /// A switch to any account of this provider is under way.
    var isSwitchBlocked = false
    @Binding var isExpanded: Bool
    let historyRecords: () -> [UsageHistoryRecord]
    let switchCLI: () -> Void
    let openDashboard: () -> Void
    let beginCLILogin: () -> Void
    /// Re-authenticate this account without changing the active account. Only
    /// meaningful for non-active rows; the plain `beginCLILogin` activates.
    var beginCLILoginWithoutSwitching: () -> Void = {}
    let captureCLI: () -> Void
    var useCodexReset: () -> Void = {}
    var setAutoUseCodexResets: (Bool) -> Void = { _ in }
    var movePriorityUp: () -> Void = {}
    var movePriorityDown: () -> Void = {}
    let rename: (String) -> Void
    let remove: () -> Void
    var retry: () -> Void = {}
    var authorizeCredentials: (CredentialAuthorizationSource) -> Void = { _ in }

    @State private var showsRenameAlert = false
    @State private var renameText = ""
    @State private var showsBillingDetails = false
    @State private var showsCodexResetDetails = false
    @State private var showsHistory = false
    @State private var isHovered = false
    @State private var presentationNow = Date()
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    // Stored, not built in `body`, for the same reason as MenuRootView's
    // session ticker: a publisher created during a body evaluation is a new
    // instance each time, so `onReceive` resubscribes and restarts the 60 s
    // countdown. This row re-renders on its own hover state, so moving the
    // pointer across cards could keep the clock from ever firing.
    private let presentationTicker = Timer.publish(every: 60, on: .main, in: .common).autoconnect()

    private var presentation: AccountRowPresentation {
        AccountRowPresentation(
            profile: profile,
            snapshot: snapshot,
            hasStoredSnapshot: hasStoredSnapshot,
            storedCredentialAvailability: storedCredentialAvailability,
            sharesActiveCredentialChain: sharesActiveCredentialChain,
            refreshState: refreshState,
            adviceReason: adviceReason,
            estimates: estimates,
            loginExpiresAt: loginExpiresAt,
            showOrganizationName: showOrganizationName,
            now: presentationNow
        )
    }

    var body: some View {
        VStack(alignment: .leading, spacing: DS.Spacing.md) {
            header
            gauges

            if isExpanded && hasExpandableDetails {
                expandedDetails
                    .transition(.opacity.combined(with: .move(edge: .top)))
            }

            if showsSwitchProgress {
                HStack(spacing: DS.Spacing.sm) {
                    ProgressView().controlSize(.small)
                    Text("Switching to this account…")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                .accessibilityElement(children: .combine)
                .transition(.opacity)
            }

            statusStrip
        }
        .padding(DS.Spacing.cardPadding)
        .cardSurface(
            tint: presentation.emphasizesDefault ? DS.accent : nil,
            isEmphasized: presentation.emphasizesDefault,
            isHovered: isHovered
        )
        .onHover { isHovered = $0 }
        .animation(reduceMotion ? nil : DS.Motion.standard, value: isExpanded)
        .animation(reduceMotion ? nil : DS.Motion.quick, value: isHovered)
        .animation(reduceMotion ? nil : DS.Motion.quick, value: showsSwitchProgress)
        .onAppear { presentationNow = Date() }
        .onReceive(presentationTicker) { presentationNow = $0 }
        .accessibilityActions {
            if hasExpandableDetails {
                Button(isExpanded ? "Collapse usage details" : "Expand usage details") {
                    isExpanded.toggle()
                }
            }
        }
        .onChange(of: hasExpandableDetails) { _, hasDetails in
            if !hasDetails {
                isExpanded = false
            }
        }
        .alert("Rename \(profile.label)", isPresented: $showsRenameAlert) {
            TextField("Account name", text: $renameText)
            Button("Rename") { rename(renameText) }
            Button("Cancel", role: .cancel) {}
        }
        .sheet(isPresented: $showsHistory) {
            UsageHistoryChartView(
                profile: profile,
                records: historyRecords(),
                currentWindows: presentation.gauges.visible
            )
        }
    }

    // MARK: Row 1 — header

    private var header: some View {
        VStack(alignment: .leading, spacing: DS.Spacing.xs) {
            HStack(spacing: DS.Spacing.tight) {
                Circle()
                    .fill(DS.riskColor(presentation.riskLevel))
                    .frame(width: 9, height: 9)
                    .accessibilityHidden(true)

                Text(profile.label)
                    .font(.system(size: 14, weight: .semibold))
                    .lineLimit(1)
                    .layoutPriority(1)

                if profile.isActiveCLI {
                    Badge(text: "CLI default", color: presentation.emphasizesDefault ? DS.accent : .secondary)
                        .help("Selected for new terminal sessions on this Mac. Sign-in may still be required.")
                }

                if priorityCount > 1 {
                    Badge(text: "Priority \(priorityIndex + 1)", color: .secondary)
                        .help("Automatic switching prefers lower priority numbers; priority \(priorityCount) is used last.")
                }

                if let billingBadge = presentation.billingBadge {
                    Button {
                        showsBillingDetails = true
                    } label: {
                        Badge(text: billingBadge.text, color: DS.presentationColor(billingBadge.tone))
                    }
                    .buttonStyle(.plain)
                    .help(billingBadge.help)
                }

                let resetPresentation = CodexResetPresentation(
                    snapshot: snapshot,
                    redemptionState: codexResetState
                )
                if let resetBadge = resetPresentation.badgeText,
                   let availableCount = resetPresentation.availableCount {
                    Button {
                        showsCodexResetDetails = true
                    } label: {
                        Badge(
                            text: resetBadge,
                            color: availableCount > 0 ? DS.accent : .secondary
                        )
                    }
                    .buttonStyle(.plain)
                    .help("View and use earned Codex rate-limit resets")
                    .popover(isPresented: $showsCodexResetDetails, arrowEdge: .bottom) {
                        CodexResetStatusView(
                            profile: profile,
                            snapshot: snapshot,
                            redemptionState: codexResetState,
                            useReset: useCodexReset,
                            setAutomatic: setAutoUseCodexResets
                        )
                        .padding(DS.Spacing.md)
                        .frame(width: 340)
                    }
                }

                Spacer(minLength: 0)

                actionsMenu

                if hasExpandableDetails {
                    Button {
                        withAnimation(reduceMotion ? nil : DS.Motion.standard) {
                            isExpanded.toggle()
                        }
                    } label: {
                        Image(systemName: "chevron.down")
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundStyle(.tertiary)
                            .rotationEffect(.degrees(isExpanded ? 180 : 0))
                            .frame(width: 18, height: 18)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .help(isExpanded ? "Hide usage details" : "Show usage details")
                    .accessibilityLabel(isExpanded ? "Hide usage details" : "Show usage details")
                }
            }

            Text(presentation.identityText)
                .font(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .help(presentation.identityText)
                .padding(.leading, 15)
        }
    }

    private var actionsMenu: some View {
        Menu {
            if !profile.isActiveCLI {
                Button("Switch CLI to This Account", systemImage: "arrow.triangle.2.circlepath") {
                    switchCLI()
                }
                .disabled(isSwitchBlocked || !presentation.manualSwitchEligibility.isEligible)
                .help(presentation.switchHelp)
                Divider()
            }
            Button("Open Dashboard…") { openDashboard() }
            if profile.isActiveCLI {
                Button("Log In via Terminal") { beginCLILogin() }
                Button("Save CLI Snapshot Now") { captureCLI() }
            } else {
                Button("Log In via Terminal") { beginCLILoginWithoutSwitching() }
                    .disabled(nonActivatingLoginBlocker != nil)
                    .help(
                        nonActivatingLoginBlocker
                            ?? "Re-authenticate this account in Terminal but keep the current account active."
                    )
                Button("Log In and Switch") { beginCLILogin() }
                    .help("Log in and make this the active account.")
            }
            Divider()
            Button("Usage History…") { showsHistory = true }
            Button("Billing Details…") { showsBillingDetails = true }
            if priorityCount > 1 {
                Divider()
                Button("Move Up in Priority", systemImage: "arrow.up") { movePriorityUp() }
                    .disabled(priorityIndex == 0)
                Button("Move Down in Priority", systemImage: "arrow.down") { movePriorityDown() }
                    .disabled(priorityIndex == priorityCount - 1)
            }
            Divider()
            Button("Rename…") {
                renameText = profile.label
                showsRenameAlert = true
            }
            Button("Remove…", role: .destructive) { remove() }
        } label: {
            Image(systemName: "ellipsis")
                .frame(width: 20, height: 18)
        }
        .menuStyle(.borderlessButton)
        .fixedSize()
        .help("More actions")
        // Anchored here (not on the conditional badge) so the menu's
        // "Billing Details…" works for healthy accounts with no badge.
        .popover(isPresented: $showsBillingDetails, arrowEdge: .bottom) {
            BillingStatusView(snapshot: snapshot, planLabel: profile.planLabel)
                .padding(DS.Spacing.md)
                .frame(width: 320)
        }
    }

    @ViewBuilder
    private var gauges: some View {
        let windows = presentation.gauges.visible
        if !windows.isEmpty {
            LazyVGrid(
                columns: gaugeColumns(count: windows.count),
                alignment: .leading,
                spacing: 0
            ) {
                ForEach(windows) { window in
                    // Only the window the presentation elected carries the
                    // forecast, so a card never shows two competing pace
                    // captions — and stale or pre-reset readings stay silent.
                    UsageGauge(
                        window: window,
                        depletesAt: presentation.paceForecast?.windowID == window.id
                            ? presentation.paceForecast?.depletesAt
                            : nil,
                        // Curves on (a non-empty map) but no history for this
                        // window: an empty series, so it still lines up.
                        readings: windowReadings.isEmpty ? nil : windowReadings[window.id] ?? [],
                        projectedDepletion: projectedDepletion(for: window),
                        showsPace: presentation.showsPace
                    )
                }
            }
            .transition(.opacity.combined(with: .move(edge: .top)))
        } else {
            if let last = snapshot?.lastRefreshed, presentation.riskLevel == .stale, !presentation.rowMessages.isEmpty {
                Label("No current usage · Last read \(last.formatted(.relative(presentation: .named)))",
                      systemImage: "clock")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            } else {
                Label("Usage unavailable", systemImage: "gauge.with.dots.needle.33percent")
                    .font(.caption)
                    .foregroundStyle(.tertiary)
            }
        }
    }

    /// Every window draws its own runway, not just the one carrying the card's
    /// pace caption, but only from readings the card trusts.
    private func projectedDepletion(for window: UsageWindow) -> Date? {
        guard presentation.showsPace,
              case .depletesAt(let date)? = estimates[window.id] else {
            return nil
        }
        return date
    }

    private var hasExpandableDetails: Bool {
        presentation.gauges.showsPreResetNote
            || presentation.gauges.needsSessionCaptureNote
    }

    @ViewBuilder
    private var expandedDetails: some View {
        let groups = presentation.gauges

        VStack(alignment: .leading, spacing: DS.Spacing.md) {
            if groups.showsPreResetNote, let last = snapshot?.lastRefreshed {
                Label(
                    "Last reading before reset — checked \(last.formatted(.relative(presentation: .named)))",
                    systemImage: "clock.arrow.circlepath"
                )
                .font(.caption2)
                .foregroundStyle(.tertiary)
            }

            if groups.needsSessionCaptureNote {
                Label("Session not captured", systemImage: "clock.badge.questionmark")
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
                    .help("The last reading predates session-limit support; the next refresh adds it.")
            }
        }
    }

    private func gaugeColumns(count: Int) -> [GridItem] {
        Array(
            repeating: GridItem(
                .flexible(minimum: 0),
                spacing: DS.Spacing.md,
                alignment: .top
            ),
            count: count
        )
    }

    // MARK: Actionable status strip (omitted for ordinary accounts)

    @ViewBuilder
    private var statusStrip: some View {
        // A failed refresh takes precedence over the quiet note: the account is
        // showing stale or absent numbers for a reason the user can act on.
        // Depletion forecasts stay out of here entirely — they ride along in
        // the gauge caption rather than claiming a tinted strip of their own.
        let problems = presentation.rowMessages
        let note = problems.isEmpty ? presentation.footerNote : nil
        if !problems.isEmpty || note != nil {
            VStack(alignment: .leading, spacing: DS.Spacing.tight) {
                ForEach(Array(problems.enumerated()), id: \.offset) { _, problem in
                    HStack(spacing: DS.Spacing.sm) {
                        Label(problem.text, systemImage: problem.icon)
                            .font(.caption)
                            .foregroundStyle(DS.presentationColor(problem.tone))
                            .lineLimit(2)
                            .help(problem.help)
                        if let actionTitle = problem.action.title {
                            Spacer(minLength: 0)
                            Button(actionTitle) { perform(problem.action) }
                                .buttonStyle(.borderless)
                                .controlSize(.small)
                                .disabled(
                                    problem.action == .switchCLI
                                        && (isSwitchBlocked || !presentation.manualSwitchEligibility.isEligible)
                                )
                                .help(
                                    problem.action == .switchCLI
                                        ? (presentation.manualSwitchEligibility.blockerReason ?? problem.help)
                                        : problem.help
                                )
                        }
                    }
                }
                if let note, problems.isEmpty {
                    Label(note.text, systemImage: note.icon)
                        .font(.caption)
                        .foregroundStyle(DS.presentationColor(note.tone))
                        .lineLimit(2)
                        .help(note.help)
                }
            }
            .lineLimit(2)
            .padding(.horizontal, DS.Spacing.md)
            .padding(.vertical, DS.Spacing.sm)
            .background(
                (problems.first.map { DS.presentationColor($0.tone) }
                    ?? note.map { DS.presentationColor($0.tone) }
                    ?? Color.secondary).opacity(0.065),
                in: RoundedRectangle(cornerRadius: DS.Radius.small, style: .continuous)
            )
            .transition(.opacity.combined(with: .move(edge: .top)))
        }
    }

    private func perform(_ action: AccountRowAction) {
        switch action {
        case .none:
            break
        case .retry:
            retry()
        case .login:
            beginCLILogin()
        case .renew:
            if presentation.renewalActivatesAccount {
                beginCLILogin()
            } else {
                beginCLILoginWithoutSwitching()
            }
        case .switchCLI:
            switchCLI()
        case .authorize(let source):
            authorizeCredentials(source)
        }
    }

    private var nonActivatingLoginBlocker: String? {
        guard !profile.isActiveCLI, profile.provider == .claude else {
            return nil
        }
        let credentialAvailability = storedCredentialAvailability
            ?? (hasStoredSnapshot ? .available : .missing)
        let loginIsExpired = credentialAvailability == .available
            && loginExpiresAt.map({ presentationNow >= $0 }) == true
        if sharesActiveCredentialChain {
            // An expired login can't be switched to, so only a login that
            // activates this account gets out of an expired shared chain.
            return loginIsExpired
                ? "This profile shares the active Claude login, which has expired. Log in and switch instead."
                : "This profile shares the active Claude login. Switch to it before renewing."
        }
        if !loginIsExpired, case .switchRequired = refreshState {
            return "This profile shares the active Claude login. Switch to it before renewing."
        }
        return nil
    }
}

/// Earned-reset details and controls live behind the compact count badge so
/// every Codex account keeps its normal two-gauge layout.
private struct CodexResetStatusView: View {
    let profile: AccountProfile
    let snapshot: UsageSnapshot?
    let redemptionState: CodexResetRedemptionState
    let useReset: () -> Void
    let setAutomatic: (Bool) -> Void

    private var availability: CodexRateLimitResetAvailability? {
        snapshot?.codexRateLimitResetAvailability
    }

    private var presentation: CodexResetPresentation {
        CodexResetPresentation(snapshot: snapshot, redemptionState: redemptionState)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: DS.Spacing.md) {
            Label(title, systemImage: "arrow.counterclockwise.circle.fill")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle((availability?.availableCount ?? 0) > 0 ? DS.accent : .secondary)
                .symbolRenderingMode(.hierarchical)

            Text("Earned resets restore the Codex rate-limit windows OpenAI marks as eligible. They are separate from paid usage credits.")
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            if let credits = availability?.credits {
                if !credits.isEmpty {
                    VStack(alignment: .leading, spacing: DS.Spacing.sm) {
                        ForEach(credits) { credit in
                            VStack(alignment: .leading, spacing: 2) {
                                Text(credit.title.flatMap { $0.isEmpty ? nil : $0 } ?? "Rate-limit reset")
                                    .font(.caption.weight(.medium))
                                if let description = credit.description, !description.isEmpty {
                                    Text(description)
                                        .font(.caption2)
                                        .foregroundStyle(.secondary)
                                }
                                if let expiry = credit.expiresAt {
                                    Text("Expires \(AbsoluteTimestamp.text(expiry))")
                                        .font(.caption2)
                                        .foregroundStyle(.tertiary)
                                }
                            }
                        }
                        if let availability, availability.availableCount > credits.count {
                            Text("\(availability.availableCount - credits.count) additional reset details were not returned by OpenAI.")
                                .font(.caption2)
                                .foregroundStyle(.tertiary)
                        }
                    }
                }
            } else if (availability?.availableCount ?? 0) > 0 {
                Text("OpenAI returned the available count without individual reset details.")
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
            }

            Divider()

            Toggle(
                "Use automatically at a hard limit",
                isOn: Binding(
                    get: { profile.autoUseCodexRateLimitResets },
                    set: setAutomatic
                )
            )
            .toggleStyle(.switch)
            .controlSize(.small)

            Text("Off by default for each account. When enabled, Limit Lifeboat uses a reset before considering an automatic account switch.")
                .font(.caption2)
                .foregroundStyle(.tertiary)
                .fixedSize(horizontal: false, vertical: true)

            presentationMessage

            stateMessage

            Button(action: useReset) {
                if redemptionState.isBusy {
                    HStack(spacing: DS.Spacing.sm) {
                        ProgressView().controlSize(.small)
                        Text("Using Reset…")
                    }
                } else {
                    Text("Use One Reset…")
                }
            }
            .buttonStyle(.borderedProminent)
            .disabled(!presentation.canRedeem)
            .help("Requires confirmation and asks OpenAI to select one available reset")
        }
        .padding(DS.Spacing.lg)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var title: String {
        let count = availability?.availableCount ?? 0
        return "\(count) earned \(count == 1 ? "reset" : "resets") available"
    }

    @ViewBuilder
    private var presentationMessage: some View {
        if case .stale = presentation.state {
            Label("Refresh this account before using a reset.", systemImage: "clock.arrow.circlepath")
                .font(.caption)
                .foregroundStyle(DS.presentationColor(.warning))
        }
    }

    @ViewBuilder
    private var stateMessage: some View {
        switch redemptionState {
        case .idle:
            EmptyView()
        case .redeeming:
            Label("OpenAI is processing this reset…", systemImage: "clock")
                .font(.caption)
                .foregroundStyle(.secondary)
        case .refreshRequired(let reason):
            Label(reason, systemImage: "arrow.clockwise.circle")
                .font(.caption)
                .foregroundStyle(DS.presentationColor(.warning))
                .fixedSize(horizontal: false, vertical: true)
        case .failed(let reason):
            Label(reason, systemImage: "exclamationmark.triangle")
                .font(.caption)
                .foregroundStyle(DS.presentationColor(.warning))
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}

/// Full billing-mode explanation; lives in the badge/menu popover since the
/// card itself only carries a badge for noteworthy modes.
struct BillingStatusView: View {
    let snapshot: UsageSnapshot?
    var planLabel: String? = nil
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    var body: some View {
        VStack(alignment: .leading, spacing: DS.Spacing.sm) {
            Label(title, systemImage: icon)
                .font(.subheadline.weight(.medium))
                .foregroundStyle(color)
                .symbolRenderingMode(.hierarchical)
                .fixedSize(horizontal: false, vertical: true)
            Text(detail)
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            if let spendText {
                Label(spendText, systemImage: "creditcard")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if let planLabel, !planLabel.isEmpty {
                Label("\(planLabel) plan", systemImage: "person.text.rectangle")
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
            }
        }
        .padding(DS.Spacing.lg)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            reduceTransparency ? Color(nsColor: .controlBackgroundColor) : color.opacity(0.055),
            in: RoundedRectangle(cornerRadius: DS.Radius.medium, style: .continuous)
        )
        .overlay {
            RoundedRectangle(cornerRadius: DS.Radius.medium, style: .continuous)
                .strokeBorder(color.opacity(0.12), lineWidth: 0.5)
        }
    }

    private var mode: BillingUsageMode {
        snapshot?.billingUsageMode ?? .unknown
    }

    /// Month-to-date overage spend, shown whenever overage is enabled (spend
    /// is nil when it is off). Cumulative for the billing month, so it stays
    /// visible after windows reset without implying active billing.
    private var spendText: String? {
        snapshot?.payAsYouGoSpend?.summaryText
    }

    private var title: String {
        switch mode {
        case .includedSubscription:
            return "Within included subscription usage"
        case .includedSubscriptionNearLimit:
            return "Included usage — near limit"
        case .overLimitPayAsYouGo:
            return "Pay-as-you-go — credits likely in use"
        case .payAsYouGoVisible:
            return "Credits visible — included usage unclear"
        case .needsLogin:
            return "Sign in to read billing mode"
        case .unknown:
            return "Billing mode unknown"
        }
    }

    private var detail: String {
        guard let snapshot else {
            return "No usage snapshot yet."
        }

        var parts: [String] = []
        switch mode {
        case .includedSubscription:
            parts.append(includedUsageText(snapshot, prefix: "Included subscription"))
            parts.append("Not over the included limit.")
        case .includedSubscriptionNearLimit:
            parts.append(includedUsageText(snapshot, prefix: "Included subscription"))
            parts.append("Usage credits may apply after the included limit.")
        case .overLimitPayAsYouGo:
            parts.append("Included usage appears depleted or unavailable.")
            parts.append("Usage beyond the plan may be billed as usage credits (pay-as-you-go).")
        case .payAsYouGoVisible:
            parts.append("Credit/pay-as-you-go data was found, but included usage is unclear.")
        case .needsLogin:
            parts.append("Connect or refresh this account before trusting billing mode.")
        case .unknown:
            parts.append(snapshot.message.isEmpty ? "No billing mode signal was recognized." : snapshot.message)
        }

        if let creditStatus = snapshot.creditStatus, !creditStatus.isEmpty {
            parts.append(creditStatus)
        }

        return parts.joined(separator: " ")
    }

    private var icon: String {
        switch mode {
        case .includedSubscription:
            return "checkmark.circle.fill"
        case .includedSubscriptionNearLimit:
            return "exclamationmark.triangle.fill"
        case .overLimitPayAsYouGo:
            return "creditcard.fill"
        case .payAsYouGoVisible:
            return "creditcard"
        case .needsLogin:
            return "person.crop.circle.badge.exclamationmark"
        case .unknown:
            return "questionmark.circle"
        }
    }

    private var color: Color {
        DS.billingColor(mode)
    }

    private func includedUsageText(_ snapshot: UsageSnapshot, prefix: String) -> String {
        if let used = snapshot.usedFraction {
            return "\(prefix): \(UsagePercent.leftText(usedPercent: used * 100))."
        }
        if let remaining = snapshot.includedRemaining, let limit = snapshot.includedLimit {
            return "\(prefix): \(format(remaining)) / \(format(limit)) remaining."
        }
        return "\(prefix): usage amount recognized."
    }

    private func format(_ value: Double) -> String {
        if value.rounded() == value {
            return String(Int(value))
        }
        return String(format: "%.1f", value)
    }
}

/// A compact quota gauge sized to share one row with every limit on the account.
struct UsageGauge: View {
    let window: UsageWindow
    /// When the recent pace projects this limit running out before it resets.
    /// Drives the caption; only the card's most urgent window carries it.
    var depletesAt: Date? = nil
    /// Stored readings for this window. Nil keeps the plain fill bar.
    var readings: [BurnRateEstimator.Reading]? = nil
    /// This window's own projected depletion, drawn on its runway.
    var projectedDepletion: Date? = nil
    /// False for readings the card flags as stale or pre-reset: the runway
    /// then draws history only, with no pace.
    var showsPace = true
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        TimelineView(.periodic(from: .now, by: 60)) { context in
            let runway = runway(now: context.date)
            VStack(alignment: .leading, spacing: 5) {
                // The rate is a nice-to-have; the label is not. Drop the rate
                // before truncating a long label like "Weekly (Opus)".
                ViewThatFits(in: .horizontal) {
                    header(rate: runway?.ratePerHour.flatMap(UsageRatePhrase.text(perHour:)))
                    header(rate: nil)
                }

                if let runway {
                    RunwayTrack(runway: runway, tint: riskColor)
                        .frame(height: DS.Gauge.runwayHeight)
                } else {
                    GeometryReader { proxy in
                        ZStack(alignment: .leading) {
                            Capsule()
                                .fill(Color.primary.opacity(0.09))
                            Capsule()
                                .fill(riskColor)
                                .frame(width: fillWidth(in: proxy.size.width))
                        }
                        .animation(reduceMotion ? nil : DS.Motion.progress, value: window.usedFraction)
                    }
                    .frame(height: DS.Gauge.barHeight)
                    // With curves on, a gauge without history keeps the
                    // runway's height so captions line up across the card.
                    .frame(height: readings == nil ? nil : DS.Gauge.runwayHeight)
                }

                if let caption = caption(now: context.date) {
                    caption
                        .font(.caption2)
                        .lineLimit(1)
                        // Two-part captions run ~145pt; a card crowded with
                        // four gauges gives each about 140pt. Shrinking beats
                        // truncating the forecast off the end.
                        .minimumScaleFactor(0.85)
                        .monospacedDigit()
                }
            }
            .help(gaugeHelp(runway: runway))
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(window.label)
            .accessibilityValue(accessibilityValue(now: context.date, runway: runway))
        }
    }

    private func header(rate: String?) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: DS.Spacing.xs) {
            Text(window.label)
                .font(.caption2.weight(.medium))
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .truncationMode(.tail)
                .help(window.label)
                .layoutPriority(1)

            Spacer(minLength: DS.Spacing.xs)

            if let rate {
                Text(rate)
                    .font(.system(size: 10, weight: .medium, design: .rounded))
                    .foregroundStyle(.tertiary)
                    .monospacedDigit()
                    .fixedSize()
            }

            HStack(alignment: .firstTextBaseline, spacing: 2) {
                Text(usageValue)
                    .font(.system(size: 12, weight: .semibold, design: .rounded))
                    .monospacedDigit()
                    .contentTransition(.numericText())
                    .animation(reduceMotion ? nil : DS.Motion.quick, value: usageValue)
                Text("left")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
            .fixedSize(horizontal: true, vertical: false)
        }
    }

    private func runway(now: Date) -> UsageRunway? {
        guard let readings else {
            return nil
        }
        return UsageRunwayBuilder().runway(
            window: window,
            readings: readings,
            depletesAt: projectedDepletion,
            showsPace: showsPace,
            now: now
        )
    }

    /// The gauge footer: reset timing, plus the pace forecast when one is
    /// live. The forecast sits one step brighter than the reset text so it
    /// reads as the newer fact without needing an alarm color of its own.
    private func caption(now: Date) -> Text? {
        let resetText = UsageResetTiming.compactText(
            resetDate: window.resetDate,
            resetDescription: window.resetDescription,
            now: now
        )
        let paceText = depletesAt.flatMap {
            UsageResetTiming.compactPaceText(depletesAt: $0, now: now)
        }
        let resetStyle: HierarchicalShapeStyle = window.resetHasElapsed(asOf: now)
            ? .secondary
            : .tertiary

        switch (resetText, paceText) {
        case let (reset?, pace?):
            return Text(reset).foregroundStyle(resetStyle)
                + Text(" · ").foregroundStyle(resetStyle)
                + Text(pace).foregroundStyle(HierarchicalShapeStyle.secondary)
        case let (reset?, nil):
            return Text(reset).foregroundStyle(resetStyle)
        case let (nil, pace?):
            return Text(pace).foregroundStyle(HierarchicalShapeStyle.secondary)
        case (nil, nil):
            return nil
        }
    }

    private var resetHelp: String? {
        if let date = window.resetDate {
            return "Resets \(AbsoluteTimestamp.text(date))"
        }
        return window.resetDescription.map { "Resets \($0)" }
    }

    /// The bar shows what is left, like the number above it: it drains as
    /// the limit is used.
    private func fillWidth(in totalWidth: CGFloat) -> CGFloat {
        let fraction = Double(UsagePercent.left(usedPercent: window.usedPercent)) / 100
        guard fraction > 0 else {
            return 0
        }
        return max(4, totalWidth * CGFloat(min(fraction, 1)))
    }

    private var usageValue: String {
        UsagePercent.leftValue(usedPercent: window.usedPercent)
    }

    private func accessibilityValue(now: Date, runway: UsageRunway?) -> String {
        var parts = ["\(usageValue) left"]
        if let rate = runway?.ratePerHour.flatMap(UsageRatePhrase.text(perHour:)) {
            parts.append("using \(rate)")
        }
        if let resetText = UsageResetTiming.compactText(
            resetDate: window.resetDate,
            resetDescription: window.resetDescription,
            now: now
        ) {
            parts.append(resetText)
        }
        if let depletesAt,
           let paceText = UsageResetTiming.compactPaceText(depletesAt: depletesAt, now: now) {
            parts.append(paceText)
        }
        return parts.joined(separator: ", ")
    }

    private func gaugeHelp(runway: UsageRunway?) -> String {
        var lines = [window.label, "\(usageValue) left"]
        if let rate = runway?.ratePerHour.flatMap(UsageRatePhrase.text(perHour:)) {
            lines.append("Recent pace: \(rate)")
        }
        if let resetHelp {
            lines.append(resetHelp)
        }
        if let depletion = depletesAt ?? projectedDepletion {
            var line = "At the current pace, this limit runs out around \(Self.longClock(depletion))"
            if let resetDate = window.resetDate, resetDate > depletion {
                line += ", \(DurationPhrase.short(resetDate.timeIntervalSince(depletion))) before it resets."
            } else {
                line += " before it resets."
            }
            lines.append(line)
        }
        return lines.joined(separator: "\n")
    }

    private var riskColor: Color {
        DS.riskColor(window.riskLevel)
    }

    static func longClock(_ date: Date) -> String {
        AbsoluteTimestamp.text(date)
    }
}

#if DEBUG
struct AccountCardPreviewGallery: View {
    private let now = Date()

    var body: some View {
        ScrollView {
            VStack(spacing: DS.Spacing.tight) {
                previewRow(
                    id: 1,
                    label: "Work",
                    provider: .claude,
                    active: true,
                    windows: [
                        window("session", .session, "Session", 32, .healthy),
                        window("weekly", .weekly, "Weekly", 57, .healthy)
                    ]
                )

                previewRow(
                    id: 2,
                    label: "Personal Max",
                    provider: .claude,
                    windows: [
                        window("session", .session, "Session", 82, .warning),
                        window("weekly", .weekly, "Weekly", 74, .healthy),
                        window("opus", .weeklyScoped, "Opus", 94, .warning)
                    ],
                    risk: .warning,
                    estimates: ["opus": .depletesAt(now.addingTimeInterval(2 * 3600))]
                )

                previewRow(
                    id: 3,
                    label: "Codex Team",
                    provider: .codex,
                    windows: [
                        window("codex-session", .session, "5 hour", 100, .depleted),
                        window("codex-weekly", .weekly, "Weekly", 91, .warning)
                    ],
                    risk: .depleted,
                    payAsYouGoState: .enabledActive,
                    payAsYouGoSpend: PayAsYouGoSpend(
                        monthlyLimit: 5000,
                        usedCredits: 1250,
                        currency: "USD",
                        decimalPlaces: 2
                    )
                )

                previewRow(
                    id: 4,
                    label: "Travel account with a long name",
                    provider: .codex,
                    windows: [window("weekly", .weekly, "Weekly", 41, .stale)],
                    risk: .stale,
                    lastRefreshed: now.addingTimeInterval(-2 * 3600)
                )

                previewRow(
                    id: 5,
                    label: "New account",
                    provider: .claude,
                    hasSnapshot: false,
                    hasStoredSnapshot: false
                )

                previewRow(
                    id: 6,
                    label: "Research",
                    provider: .claude,
                    windows: [
                        window("session", .session, "Session", 28, .healthy),
                        window("weekly", .weekly, "All models", 62, .healthy),
                        window("opus", .weeklyScoped, "Opus", 88, .warning),
                        window("sonnet", .weeklyScoped, "Sonnet", 34, .healthy),
                        window("haiku", .weeklyScoped, "Haiku", 11, .healthy)
                    ],
                    risk: .warning
                )
            }
            .padding(10)
        }
        .background(CalmWindowBackground())
        .frame(width: DS.Popover.width, height: DS.Popover.height)
    }

    @ViewBuilder
    private func previewRow(
        id: Int,
        label: String,
        provider: Provider,
        active: Bool = false,
        windows: [UsageWindow] = [],
        risk: RiskLevel = .healthy,
        estimates: [String: BurnRateEstimate] = [:],
        payAsYouGoState: PayAsYouGoState? = nil,
        payAsYouGoSpend: PayAsYouGoSpend? = nil,
        lastRefreshed: Date? = nil,
        hasSnapshot: Bool = true,
        hasStoredSnapshot: Bool = true
    ) -> some View {
        let accountID = UUID(uuidString: String(format: "00000000-0000-0000-0000-%012d", id))!
        let profile = AccountProfile(
            id: accountID,
            provider: provider,
            label: label,
            planLabel: provider == .claude ? "Max" : "Team",
            identity: AccountIdentity(
                email: "account\(id)@example.com",
                organization: id.isMultiple(of: 2) ? "Acme" : nil,
                source: .manual
            ),
            isActiveCLI: active
        )
        let snapshot = hasSnapshot ?
            UsageSnapshot(
                accountID: accountID,
                provider: provider,
                windows: windows,
                includedRemaining: max(0, 100 - (windows.map(\.usedPercent).max() ?? 0)),
                includedLimit: 100,
                riskLevel: risk,
                source: "Preview",
                lastRefreshed: lastRefreshed ?? now,
                parseConfidence: .high,
                payAsYouGoState: payAsYouGoState,
                payAsYouGoSpend: payAsYouGoSpend
            )
            : nil

        AccountRowView(
            profile: profile,
            snapshot: snapshot,
            hasStoredSnapshot: hasStoredSnapshot,
            estimates: estimates,
            isExpanded: .constant(false),
            historyRecords: { [] },
            switchCLI: {},
            openDashboard: {},
            beginCLILogin: {},
            captureCLI: {},
            rename: { _ in },
            remove: {}
        )
    }

    private func window(
        _ id: String,
        _ kind: UsageWindowKind,
        _ label: String,
        _ usedPercent: Double,
        _ risk: RiskLevel
    ) -> UsageWindow {
        UsageWindow(
            id: id,
            kind: kind,
            label: label,
            usedPercent: usedPercent,
            resetDate: now.addingTimeInterval(4 * 3600),
            riskLevel: risk
        )
    }
}

private struct AccountCardPreviewGalleryPreviews: PreviewProvider {
    static var previews: some View {
        AccountCardPreviewGallery()
            .previewDisplayName("Compact account card states")
    }
}
#endif
