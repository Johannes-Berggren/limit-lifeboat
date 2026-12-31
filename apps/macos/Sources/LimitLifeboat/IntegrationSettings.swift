import AppKit
import LimitLifeboatCore
import SwiftUI

struct BrowserSettings: View {
    @ObservedObject var connection: ClaudeBrowserConnectionModel

    private var canEnable: Bool {
        if connection.isWorking { return false }
        if case .other = connection.status { return false }
        return connection.signedInAs != nil || connection.status == .installed
    }

    var body: some View {
        SettingsGroup("Browser login") {
            HStack {
                SettingsLabel(connection.signedInAs ?? "Not signed in",
                              "Use the same account and organization as the Claude extension in Chrome.")
                Button(connection.signedInAs == nil ? "Sign In…" : "Sign In Again…", action: connection.signIn)
                    .disabled(connection.isWorking)
            }
        }
        .onAppear { connection.refresh() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            connection.refresh()
        }

        SettingsGroup("Claude Code") {
            SettingsToggle(
                "Stay connected when switching Claude accounts",
                detail: "New sessions use this browser login even when you switch your Claude Code account.",
                isOn: Binding(
                    get: { connection.status == .installed },
                    set: connection.setEnabled
                )
            )
            .disabled(!canEnable)
            if connection.status == .needsRepair {
                Label("Turn this on to repair the browser server and reconnect your saved login.", systemImage: "wrench")
            }
            if case .other(let command) = connection.status {
                StatusBanner(text: "Another server uses the name “\(ClaudeBrowserConnection.serverName)” (\(command)). Rename it to enable this setting.",
                             systemImage: "exclamationmark.triangle.fill", color: DS.warning)
            }
            if connection.status == .installed || connection.isWorking {
                HStack {
                    if connection.status == .installed {
                        Button("Check Connection", action: connection.checkConnection)
                            .disabled(connection.isWorking)
                    }
                    if connection.isWorking { ProgressView().controlSize(.small) }
                }
            }
            if let health = connection.health {
                switch health {
                case .connected(let browsers):
                    Label(browsers == 1 ? "Connected to 1 browser." : "Connected to \(browsers) browsers.",
                          systemImage: "checkmark.circle")
                case .noBrowser:
                    StatusBanner(text: "No browser found. Open the Claude extension in Chrome and check that the account and organization match your browser login.",
                                 systemImage: "exclamationmark.triangle.fill", color: DS.danger)
                case .unavailable:
                    StatusBanner(text: "The connection didn’t start. A Claude Code update may have changed it. Turn this off to restore the built-in connection.",
                                 systemImage: "exclamationmark.triangle.fill", color: DS.danger)
                }
            }
            if let error = connection.error {
                StatusBanner(text: error, systemImage: "exclamationmark.triangle.fill", color: DS.danger)
            }
            Divider()
            SettingsLabel("Browser tools and permissions",
                          "This replaces the built-in connection with the “\(ClaudeBrowserConnection.serverName)” MCP server. Update rules that use mcp__claude-in-chrome__* to use mcp__browser__*.")
            Text("The extension may still request site access in bypass-permissions mode. This relies on an undocumented option that a Claude Code update could change.")
                .font(.callout)
                .foregroundStyle(.secondary)
        }
    }
}

struct CommandLineSettings: View {
    @ObservedObject var commandLine: CommandLineIntegrationModel

    private var hasConflict: Bool {
        if case .other = commandLine.statusLineStatus { return true }
        return commandLine.toolStatus == .occupied
    }

    var body: some View {
        SettingsGroup("Terminal") {
            SettingsToggle(
                "Install the limit-lifeboat command",
                detail: "Use it in shell prompts, tmux and scripts. The command updates with the app.",
                isOn: Binding(
                    get: { commandLine.toolStatus == .installed },
                    set: commandLine.setToolInstalled
                )
            )
            .disabled(commandLine.toolStatus == .occupied)
            if commandLine.toolStatus == .occupied {
                StatusBanner(text: "\(commandLine.linkPath) is already in use. Lifeboat won’t overwrite it.",
                             systemImage: "exclamationmark.triangle.fill", color: DS.warning)
            } else {
                Text(commandLine.linkPath)
                    .font(.callout.monospaced())
                    .foregroundStyle(.secondary)
                    .textSelection(.enabled)
            }
        }
        .onAppear { commandLine.refresh() }

        SettingsGroup("Claude Code status line") {
            SettingsToggle(
                "Show usage in Claude Code’s status line",
                detail: "See account usage and time left in the prompt cache in new sessions.",
                isOn: Binding(
                    get: { commandLine.statusLineStatus == .installed },
                    set: commandLine.setStatusLineInstalled
                )
            )
            .disabled(hasConflict)
            if case .other(let command) = commandLine.statusLineStatus {
                Text("You already have a status line (\(command)). Add `limit-lifeboat statusline` to it to show usage.")
                    .font(.callout)
                    .textSelection(.enabled)
            } else {
                Text("Enabling this installs the command and sets statusLine in ~/.claude/settings.json. Removing the command also removes Lifeboat’s status line.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
        }
        if let error = commandLine.error {
            StatusBanner(text: error, systemImage: "exclamationmark.triangle.fill", color: DS.danger)
        }
    }
}
