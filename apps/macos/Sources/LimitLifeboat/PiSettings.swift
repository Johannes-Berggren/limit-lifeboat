import AppKit
import LimitLifeboatCore
import SwiftUI

extension PiAccounts {
    enum SetupState: Equatable {
        case needsCodex
        case needsLogin
        case attention(String)
        case ready(String)
    }

    /// A saved copy alone doesn't mean Pi is signed in. In particular, a
    /// failed switch can leave the old account active with an error to show.
    var setupState: SetupState {
        guard !profiles.isEmpty else { return .needsCodex }
        if let message { return .attention(message) }
        guard let active = saved.first(where: { $0.id == status?.activeAccountId }) else {
            return .needsLogin
        }
        return .ready(active.label)
    }
}

struct PiSettings: View {
    @ObservedObject var accounts: PiAccounts
    @State private var removing: AccountProfile?
    @State private var editingLogins = false
    @State private var copied = false
    private let command = "pi auth login openai-codex"

    var body: some View {
        VStack(alignment: .leading, spacing: DS.Spacing.xl) {
            switch accounts.setupState {
            case .needsCodex:
                SettingsGroup("Connect a Codex account first") {
                    SettingsLabel("Open Limit Lifeboat from the menu bar and choose Connect for Codex.",
                                  "Once you’ve saved an account, come back here to link its Pi login.")
                }
            case .needsLogin:
                if !accounts.saved.isEmpty {
                    Text("To switch accounts, save the current Pi login or sign back in to a saved account.")
                }
                loginSteps
            case .attention(let message):
                StatusBanner(text: message, systemImage: "exclamationmark.triangle.fill", color: DS.warning)
                if accounts.status?.activeAccountId == nil { loginSteps }
            case .ready(let name):
                HStack(spacing: DS.Spacing.md) {
                    Image(systemName: "checkmark.circle.fill")
                        .font(.title)
                        .foregroundStyle(DS.success)
                        .accessibilityHidden(true)
                    SettingsLabel("You’re all set", "New Pi sessions use \(name).")
                }
            }

            if let status = accounts.status {
                let logins = accounts.saved
                SettingsGroup("Saved logins") {
                    ForEach(logins) { account in
                        if account.id != logins.first?.id { Divider() }
                        loginRow(account, status: status)
                    }
                    if status.activeAccountId != nil {
                        Divider()
                        DisclosureGroup("Add or update a Pi login", isExpanded: $editingLogins) {
                            loginInstructions
                                .padding(.top, DS.Spacing.md)
                        }
                    }
                }
                SettingsGroup("Switching") {
                    SettingsToggle(
                        "Follow Codex switches in Pi",
                        detail: status.followsCodex
                            ? "Pi follows manual and automatic Codex switches when both Pi logins are saved."
                            : "Pi stays on its current account. Turn this on to follow Codex when both Pi logins are saved.",
                        isOn: Binding(
                            get: { accounts.status?.followsCodex == true }, set: accounts.setFollowing
                        )
                    )
                }
                Text("Using a different login here changes only Pi. Existing sessions may keep their previous login.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .alert("Forget saved Pi login?", isPresented: Binding(
            get: { removing != nil }, set: { if !$0 { removing = nil } }
        ), presenting: removing) { profile in
            Button("Forget", role: .destructive) { try? accounts.forget(profile.id) }
            Button("Cancel", role: .cancel) {}
        } message: { profile in
            Text("This removes the Keychain copy for \(profile.label). Pi stays signed in.")
        }
    }

    private func loginRow(_ account: AccountProfile, status: PiStatus) -> some View {
        let current = status.activeAccountId == account.id
        return HStack(spacing: DS.Spacing.md) {
            Image(systemName: "person.crop.circle.fill")
                .font(.title2)
                .foregroundStyle(current ? DS.accent : Color.secondary)
                .accessibilityHidden(true)
            Text(account.label)
                .fontWeight(.medium)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
            if current {
                Label("Current", systemImage: "checkmark")
                    .foregroundStyle(DS.accent)
                    .fixedSize()
            } else {
                Button("Use in Pi") { accounts.use(account.id) }
                    .disabled(status.activeAccountId == nil)
                    .accessibilityLabel("Use \(account.label) in Pi")
            }
            Menu {
                Button("Forget login…", role: .destructive) { removing = account }
            } label: {
                Image(systemName: "ellipsis.circle")
                    .font(.title3)
                    .foregroundStyle(.secondary)
            }
            .menuStyle(.borderlessButton)
            .controlSize(.large)
            .tint(.secondary)
            .menuIndicator(.hidden)
            .fixedSize()
            .accessibilityLabel("Manage Pi login for \(account.label)")
        }
    }

    private var loginSteps: some View {
        SettingsGroup(accounts.saved.isEmpty ? "Link a ChatGPT account" : "Reconnect Pi") {
            loginInstructions
        }
    }

    private var loginInstructions: some View {
        VStack(alignment: .leading, spacing: DS.Spacing.md) {
            SettingsLabel("1. Sign in to Pi in Terminal",
                          "Use the same email and workspace as a saved Codex account. Already signed in? Skip to step 2.")
            HStack {
                Text(command)
                    .font(.body.monospaced())
                    .textSelection(.enabled)
                Spacer()
                Button(copied ? "Copied" : "Copy") {
                    NSPasteboard.general.clearContents()
                    copied = NSPasteboard.general.setString(command, forType: .string)
                }
                .accessibilityLabel(copied ? "Command copied" : "Copy Pi login command")
                .task(id: copied) {
                    guard copied else { return }
                    try? await Task.sleep(for: .seconds(2))
                    copied = false
                }
            }
            .padding(10)
            .background(.quaternary.opacity(0.6), in: RoundedRectangle(cornerRadius: DS.Radius.small))
            SettingsLabel("2. Save the login to Keychain on this Mac", accounts.saved.isEmpty
                          ? "Repeat for each account you want to use in Pi."
                          : "If you sign back in to a saved account, Lifeboat reconnects automatically.")
            Button("Save current Pi login") {
                accounts.refresh(save: true)
                if accounts.message == nil { editingLogins = false }
            }
            .buttonStyle(.borderedProminent)
        }
    }
}
