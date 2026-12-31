import LimitLifeboatCore
import SwiftUI

struct SwitchingSettings: View {
    @ObservedObject var settings: SettingsStore
    @ObservedObject var sessionMonitor: SessionMonitor
    private let limits = SwitchAdvisor.Configuration.standard

    var body: some View {
        SettingsGroup("Claude Code & Codex") {
            SettingsToggle(
                "Switch CLI accounts automatically",
                detail: "Switch when a session has \(Int(limits.autoSwitchTriggerRemainingPercent))% left or a weekly limit has \(Int(limits.weeklyAutoSwitchTriggerRemainingPercent))% left.",
                isOn: $settings.autoSwitchEnabled
            )
            Divider()
            DisclosureGroup("How Lifeboat chooses an account") {
                Text("Lifeboat uses the first eligible account in your priority order with at least \(Int(limits.minimumHeadroomPercent))% left and \(Int(limits.minimumImprovementPercent)) percentage points more than the current account. It can return to a higher-priority account when its quota recovers.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .padding(.top, DS.Spacing.sm)
            }
        }
        SettingsGroup("Quota runway") {
            SettingsToggle(
                "Park unstarred sessions automatically",
                detail: "When quota is running low, pause the least recently active Claude Code sessions. Star a project in the menu to keep it running.",
                isOn: $settings.autoProtectEnabled
            )
            Divider()
            DisclosureGroup("How parking works") {
                Text("Sessions pause at the next tool call until you resume them or the limit resets. Codex sessions can’t be parked. Set LIMIT_LIFEBOAT_PARK=off to exclude a session.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .padding(.top, DS.Spacing.sm)
            }
            if sessionMonitor.isParkHookInstalled {
                Divider()
                HStack {
                    SettingsLabel("Claude Code park hook", "Removing the hook also turns off automatic parking.")
                    Button("Remove") {
                        settings.autoProtectEnabled = false
                        sessionMonitor.uninstallParkHook()
                    }
                }
            }
            if let error = sessionMonitor.parkError {
                StatusBanner(text: error, systemImage: "exclamationmark.triangle.fill", color: DS.danger)
            }
        }
    }
}

struct BudgetSettings: View {
    @ObservedObject var settings: SettingsStore
    @ObservedObject var budgetMode: BudgetModeModel

    var body: some View {
        SettingsGroup("Claude Code") {
            Picker("Budget mode", selection: Binding(
                get: { budgetMode.status.mode },
                set: { budgetMode.apply($0) }
            )) {
                ForEach(BudgetMode.allCases) { mode in
                    Text(mode.displayName).tag(mode)
                }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            Text(budgetMode.status.mode.summary)
            if case .modified(let mode) = budgetMode.status {
                HStack {
                    SettingsLabel("Settings changed in Claude Code", "Switching to Quality keeps your changes.")
                    Button("Reapply \(mode.displayName)") { budgetMode.apply(mode) }
                }
            }
            Divider()
            SettingsLabel("Applies to new sessions",
                          "Lifeboat updates ~/.claude/settings.json. Quality restores your previous values. Changing model or effort mid-session would reread the conversation without using the cache.")
            if let error = budgetMode.error {
                StatusBanner(text: error, systemImage: "exclamationmark.triangle.fill", color: DS.danger)
                if budgetMode.canForgetRecord {
                    HStack {
                        Text(budgetMode.recordPath)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .truncationMode(.middle)
                            .lineLimit(1)
                        Spacer()
                        Button("Forget Saved Record") { budgetMode.forgetRecord() }
                    }
                }
            }
        }
        .onAppear { budgetMode.reload() }

        SettingsGroup("Suggestions") {
            SettingsToggle(
                "Suggest a cheaper mode",
                detail: "When quota is running low and no other account has room.",
                isOn: $settings.budgetSuggestionsEnabled
            )
        }
    }
}

struct SessionSettings: View {
    @ObservedObject var settings: SettingsStore
    @ObservedObject var sessionMonitor: SessionMonitor

    var body: some View {
        SettingsGroup("Monitoring") {
            SettingsToggle(
                "Show a 30-minute memory graph",
                detail: settings.compactMenuBarEnabled
                    ? "Visible in the popover. Choose Icon and usage in General to see it in the menu bar too."
                    : "Visible in the menu bar and popover. Turns orange or red under memory pressure.",
                isOn: $settings.memoryGraphEnabled
            )
        }

        SettingsGroup("Hold new sessions when memory is critical") {
            SettingsToggle(
                "Claude Code",
                detail: "Adds a first-prompt hook to ~/.claude/settings.json.",
                isOn: Binding(
                    get: { sessionMonitor.isPromptHookInstalled },
                    set: sessionMonitor.setPromptHookInstalled
                )
            )
            if let error = sessionMonitor.promptHookError {
                StatusBanner(text: error, systemImage: "exclamationmark.triangle.fill", color: DS.danger)
            }
            Divider()
            SettingsToggle(
                "Codex",
                detail: "Adds a hook to ~/.codex/hooks.json and approves only that hook. This can also hold /review.",
                isOn: Binding(
                    get: { sessionMonitor.isCodexPromptHookInstalled },
                    set: sessionMonitor.setCodexPromptHookInstalled
                )
            )
            if sessionMonitor.isCodexPromptHookInstalled { codexApproval }
            if let error = sessionMonitor.codexPromptHookError {
                StatusBanner(text: error, systemImage: "exclamationmark.triangle.fill", color: DS.danger)
            }
            Divider()
            DisclosureGroup("When a prompt can be held") {
                Text("While Lifeboat is running, it can hold the first prompt of a new session at most once an hour. Retries, running sessions and resumed sessions go through. Set LIMIT_LIFEBOAT_MEMORY_GUARD=off to exempt an orchestrator.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .padding(.top, DS.Spacing.sm)
            }
        }
    }

    @ViewBuilder
    private var codexApproval: some View {
        switch sessionMonitor.codexHookApproval {
        case .trusted:
            Label("Approved in Codex.", systemImage: "checkmark.circle")
                .foregroundStyle(.secondary)
        case .needsApproval:
            HStack {
                Label("Codex will ask for approval at next launch.", systemImage: "exclamationmark.circle")
                Spacer()
                Button("Approve now") { sessionMonitor.approveCodexHookNow() }
            }
        case .blockedByPolicy:
            Label("Your Codex setup is managed. Approve the hook in /hooks or ask your admin.", systemImage: "lock")
        case .disabledInCodex:
            Label("Turned off in Codex’s /hooks. Codex won’t run it.", systemImage: "minus.circle")
        case .notFound, nil:
            EmptyView()
        }
    }
}
