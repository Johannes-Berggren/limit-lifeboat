import LimitLifeboatCore
import SwiftUI

/// Links stay local to this Mac. The first explicit save enables monitoring,
/// and forgetting the last login stops it. No background sign-in or renewal.
@MainActor
final class PiAccounts: ObservableObject {
    @Published private(set) var status: PiStatus?
    @Published private(set) var message: String?
    @Published private(set) var profiles: [AccountProfile] = []

    private let store: PiLoginStore
    private let defaults: UserDefaults
    private let linksKey = "pi.linkedAccounts"
    private let followKey = "pi.followCodex"
    private var linked: Set<UUID>
    private var monitor: AuthStateMonitor?
    private var retry: Task<Void, Never>?

    init(store: PiLoginStore, defaults: UserDefaults = .standard) {
        self.store = store
        self.defaults = defaults
        linked = Set((defaults.stringArray(forKey: linksKey) ?? []).compactMap(UUID.init(uuidString:)))
    }

    var saved: [AccountProfile] { profiles.filter { linked.contains($0.id) } }

    func updateProfiles(_ accounts: [AccountProfile]) {
        let codex = accounts.filter { $0.provider == .codex }
        let changed = !profiles.elementsEqual(codex) {
            $0.id == $1.id && $0.identity?.accountID == $1.identity?.accountID &&
                $0.identity?.email == $1.identity?.email
        }
        profiles = codex
        if changed && !linked.isEmpty {
            watch()
            refresh()
        }
    }

    private func watch() {
        guard monitor == nil else { return }
        monitor = AuthStateMonitor(homeDirectory: store.home, piOnly: true) { [weak self] _ in
            Task { @MainActor [weak self] in self?.refresh() }
        }
    }

    private func publish(active: UUID?) {
        let ids = saved.map(\.id)
        status = ids.isEmpty ? nil : PiStatus(
            accountIds: ids,
            activeAccountId: active.flatMap { ids.contains($0) ? $0 : nil },
            followsCodex: defaults.bool(forKey: followKey)
        )
    }

    func setFollowing(_ enabled: Bool) {
        guard !linked.isEmpty else { return }
        defaults.set(enabled, forKey: followKey)
        publish(active: status?.activeAccountId)
    }

    func refresh(save: Bool = false, retryBusy: Bool = true) {
        retry?.cancel()
        guard save || !linked.isEmpty else { return }
        do {
            let current = try store.inspect(profiles: profiles, linked: linked, save: save)
            if save {
                linked.insert(current)
                defaults.set(linked.map(\.uuidString), forKey: linksKey)
                watch()
            }
            publish(active: current)
            message = linked.contains(current) ? nil : "Save the current Pi login before switching."
        } catch {
            let failure = error as? PiLoginStore.Failure ?? .vault
            publish(active: nil)
            message = failure.localizedDescription
            if case .busy = failure, retryBusy && !save {
                retry = Task { [weak self] in
                    do { try await Task.sleep(for: .seconds(1)) } catch { return }
                    self?.refresh(retryBusy: false)
                }
            }
        }
    }

    @discardableResult
    func use(_ id: UUID) -> UUID? {
        do {
            let previous = try store.activate(id, profiles: profiles, linked: linked)
            publish(active: id)
            message = nil
            return previous
        } catch {
            let failure = error as? PiLoginStore.Failure ?? .vault
            refresh()
            message = failure.localizedDescription
            return nil
        }
    }

    func followSwitch(to id: UUID) -> String? {
        guard status?.followsCodex == true else { return nil }
        return use(id) == nil ? message : nil
    }

    func forget(_ id: UUID) throws {
        guard linked.contains(id) else { return }
        do { try store.forget(id) } catch {
            message = PiLoginStore.Failure.vault.localizedDescription
            throw PiLoginStore.Failure.vault
        }
        linked.remove(id)
        defaults.set(linked.map(\.uuidString), forKey: linksKey)
        if linked.isEmpty {
            defaults.removeObject(forKey: followKey)
            monitor = nil
            retry?.cancel()
        }
        publish(active: status?.activeAccountId)
        message = nil
    }
}

struct PiAccountsSection: View {
    @ObservedObject var accounts: PiAccounts
    @State private var removing: AccountProfile?

    var body: some View {
        Section("Pi · ChatGPT") {
            Text("Sign in separately for each saved Codex account, then save its Pi login in Keychain on this Mac.")
                .font(.caption).foregroundStyle(.secondary)
            Text("pi auth login openai-codex").font(.body.monospaced()).textSelection(.enabled)
            Button("Save current Pi login") { accounts.refresh(save: true) }
            ForEach(accounts.saved) { account in
                LabeledContent(account.label) {
                    if accounts.status?.activeAccountId == account.id {
                        Text("Pi default").foregroundStyle(.secondary)
                    } else {
                        Button("Use in Pi") { accounts.use(account.id) }
                            .disabled(accounts.status?.activeAccountId == nil)
                    }
                    Button("Forget…") { removing = account }
                }
            }
            if let status = accounts.status {
                Toggle("Follow Codex switches in Pi", isOn: Binding(
                    get: { status.followsCodex }, set: { accounts.setFollowing($0) }
                ))
                Text("After a manual or automatic Codex switch, Pi follows only if both logins are saved. Existing sessions may keep their previous login.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            if let message = accounts.message {
                Label(message, systemImage: "exclamationmark.triangle").foregroundStyle(.secondary)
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
}
