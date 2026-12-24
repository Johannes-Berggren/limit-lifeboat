import Combine
import CryptoKit
import Foundation
import LocalAuthentication

// The app receives only the public projection. Signing keys, setup tokens
// and mailbox contents stay inside the sharing target.
package struct DeliverySummary {
    package struct Peer: Identifiable {
        package let id, device: UUID
        package let trusted, answer, confirmed: Bool
        package let code: String?
    }
    package struct Source: Identifiable {
        package let id: UUID
        package let label: String
        package let rejected: Bool
    }
    package struct Access: Identifiable {
        package let id, pair, source, device: UUID
        package let label: String
        package let outgoing, rejected: Bool
        package let phase: DeliveryPhase
    }
    package let device: UUID
    package let account: UUID?
    package let active: Bool
    package var peers: [Peer] = []
    package var available: [UUID] = []
    package var sources: [Source] = []
    package var access: [Access] = []

    init(_ state: DeliveryState, endpoint: RelayEndpoint) throws {
        device = state.identity.id
        account = state.identity.account
        active = state.identity.active
        guard active else { return }
        peers = try state.pairs.map { peer in
            let compare = !peer.trusted && peer.remote != nil && peer.secret != nil
            return Peer(id: peer.id, device: peer.device, trusted: peer.trusted,
                        answer: peer.secret == nil, confirmed: peer.confirmed,
                        code: compare ? try state.keys(peer, endpoint).id : nil)
        }
        available = state.devices.filter { id in !peers.contains { $0.device == id } }
        sources = state.tokens.map { Source(id: $0.id, label: $0.label, rejected: $0.rejected) }
        access = try state.grants.filter { $0.phase != .removed }.map {
            Access(id: $0.id, pair: $0.pair, source: $0.source, device: try state.link($0.pair).device,
                   label: $0.label, outgoing: $0.outgoing, rejected: $0.rejected, phase: $0.phase)
        }
    }
}

@MainActor
package final class DeliveryClient: ObservableObject {
    @Published package private(set) var summary: DeliverySummary?
    @Published package private(set) var status = ""
    @Published package private(set) var issue: String?
    @Published package private(set) var busy = false
    @Published package private(set) var signInCode: String?
    private let store: DeliveryStore
    private let endpoint: RelayEndpoint
    private let transport = DeliveryTransport()
    private var flow: (id: UUID, device: UUID, until: Int)?
    private var nextAttempt = 0
    private var failures = 0
    private var syncing = false
    private var worker: Task<Void, Never>?
    private var now: Int { Int(Date().timeIntervalSince1970) }
    package var synthetic: Bool { endpoint.synthetic }
    package var origin: String { endpoint.origin }

    package init(origin: String, privatePreview: Bool, group: String?, namespace: String,
                 folder: URL, validate: @escaping @Sendable () throws -> Void) throws {
        guard !privatePreview || group != nil else { throw SharingError.locked }
        endpoint = try RelayEndpoint(origin: origin, synthetic: !privatePreview)
        let scope = SHA256.hash(data: Data((origin + "/" + endpoint.mode).utf8))
            .map { String(format: "%02x", $0) }.joined()
        let keychain = SharingKeychain(namespace: namespace + ".delivery.v2." + scope,
                                       group: group, synthetic: !privatePreview)
        store = DeliveryStore(directory: folder.appendingPathComponent("DeliveryV2/" + scope),
                              keychain: keychain, validate: validate)
        worker = Task { [weak self] in
            while !Task.isCancelled {
                await self?.tick()
                try? await Task.sleep(for: .seconds(2))
            }
        }
    }

    deinit { worker?.cancel() }

    private func show(_ error: Error) {
        issue = (error as? SharingError)?.rawValue ?? "Couldn’t complete this request. Check the connection and try again."
    }

    private func project(_ state: DeliveryState) throws {
        summary = try DeliverySummary(state, endpoint: endpoint)
    }

    private func update(_ change: (inout DeliveryState) throws -> Void) throws {
        let latest = try store.edit { state in
            try change(&state)
            return state
        }
        try project(latest)
        if failures == 0 { nextAttempt = 0 }
    }

    private func edit(_ change: (inout DeliveryState) throws -> Void) {
        issue = nil
        do {
            try update {
                guard $0.identity.active, $0.identity.id == summary?.device else { throw SharingError.changed }
                try change(&$0)
            }
        } catch { show(error) }
    }

    package func begin(create: Bool) async -> URL? {
        guard !busy, flow == nil else { return nil }
        busy = true
        defer { busy = false }
        issue = nil
        do {
            let identity = try store.edit { state in
                guard !state.identity.active, !create || state.identity.account == nil else { throw SharingError.changed }
                return state.identity
            }
            try project(store.read().state)
            let reply = try await transport.send(endpoint.request("start", identity: identity, now: now))
            guard let id = reply.flow, let url = URL(string: origin + "/#" + (create ? "create/" : "login/") +
                                                    id.uuidString) else { throw RelayFailure.refused }
            flow = (id, identity.id, now + 300)
            signInCode = String(identity.id.uuidString.prefix(8)) + " · " + id.uuidString.prefix(8)
            status = "Check this Mac’s sign-in code in the browser."
            nextAttempt = 0
            return url
        } catch { show(error); return nil }
    }

    package func cancel() {
        flow = nil
        signInCode = nil
        status = ""
        nextAttempt = 0
    }

    package func signOut() async {
        guard !busy else { return }
        busy = true
        defer { busy = false }
        do {
            let identity = try store.read().state.identity
            guard identity.active else { throw SharingError.changed }
            let reply = try await transport.send(endpoint.request("logout", identity: identity, now: now))
            guard reply.signedOut == true else { throw RelayFailure.refused }
            try deactivate()
        } catch RelayFailure.signedOut {
            do { try deactivate() } catch { show(error) }
        } catch { show(error) }
    }

    private func deactivate() throws {
        try update { $0.identity.active = false }
        cancel()
        issue = nil
        status = "Sign in with the same passkey to resume. Saved items remain on this Mac."
    }

    private func tick() async {
        guard !busy, !syncing, now >= nextAttempt else { return }
        syncing = true
        defer { syncing = false }
        do {
            let snapshot = try store.read()
            var state = snapshot.state
            guard snapshot.version != nil else { summary = nil; nextAttempt = now + 30; return }
            try project(state)
            if let pending = flow {
                guard pending.until > now, pending.device == state.identity.id else { throw RelayFailure.expired }
                let reply = try await transport.send(endpoint.request("poll", identity: state.identity,
                                                                     flow: pending.id, now: now))
                guard flow?.id == pending.id, reply.pending != true else { return }
                guard let owner = reply.account else { throw RelayFailure.refused }
                try update {
                    guard $0.identity.id == pending.device, $0.identity.account == nil || $0.identity.account == owner
                    else { throw SharingError.changed }
                    $0.identity.account = owner
                    $0.identity.active = true
                }
                cancel()
                failures = 0
                return
            }
            guard state.identity.active else { nextAttempt = now + 30; return }
            if state.needsExpiry(at: now) {
                try update { try $0.expire(at: now, endpoint: endpoint) }
                state = try store.read().state
            }
            let batch = state.batch(now: now)
            let reply = try await transport.send(endpoint.request("sync", identity: state.identity,
                                                                   exchange: batch, now: now))
            guard !busy, summary?.active == true else { return }
            guard reply.account == state.identity.account, let messages = reply.messages else { throw RelayFailure.refused }
            let sent = !batch.put.isEmpty || !batch.ack.isEmpty || !batch.cancel.isEmpty
            if sent || !messages.isEmpty || reply.devices != state.devices || reply.cursor != state.cursor {
                try update {
                    guard $0.identity.id == state.identity.id else { throw SharingError.changed }
                    try $0.commit(batch, reply: reply, endpoint: endpoint, now: now)
                }
            }
            status = "Connected"
            failures = 0
            let pending = summary?.peers.contains { !$0.trusted } == true ||
                summary?.access.contains { [.offer, .approved, .queued, .waiting, .removing].contains($0.phase) } == true
            nextAttempt = now + (sent || !messages.isEmpty || pending ? 2 : 15)
        } catch RelayFailure.signedOut {
            do { try deactivate() } catch { summary = nil; show(error) }
        } catch RelayFailure.expired {
            if flow != nil { cancel(); issue = "Sign-in expired. Start again." }
            nextAttempt = now + 3
        } catch let error as RelayFailure {
            retry(limited: error == .backoff)
        } catch is URLError {
            retry(limited: false)
        } catch {
            summary = nil
            status = "Storage unavailable. Unlock this Mac to resume."
            nextAttempt = now + 10
        }
    }

    private func retry(limited: Bool) {
        failures = min(failures + 1, 6)
        nextAttempt = now + (limited ? 60 : 1 << failures) + Int.random(in: 0...3)
        status = "Connection interrupted. Saved updates will retry automatically."
    }

    package func connect(_ device: UUID) { edit { try $0.initiate(device, now: now) } }
    package func answer(_ id: UUID) { edit { try $0.answer(id, now: now) } }
    package func confirm(_ id: UUID, code: String) {
        edit { try $0.confirm(id, code: code, endpoint: endpoint, now: now) }
    }
    package func forget(_ id: UUID) { edit { try $0.forget(id) } }
    package func offer(_ source: UUID, pair: UUID) {
        edit { try $0.offer(source, to: pair, endpoint: endpoint, now: now) }
    }
    package func accept(_ id: UUID) { edit { try $0.accept(id, endpoint: endpoint, now: now) } }
    package func remove(_ id: UUID) { edit { try $0.send(id, remove: true, endpoint: endpoint, now: now) } }
    package func delete(_ id: UUID) { edit { try $0.delete(id) } }
    package func save(label: String, value: String) {
        edit { try $0.save(label: label, value: value, endpoint: endpoint) }
    }

    private func authorize(_ reason: String) async -> Bool {
        if synthetic { return true }
        let ok = try? await LAContext().evaluatePolicy(.deviceOwnerAuthentication, localizedReason: reason)
        if ok != true { issue = "Authentication cancelled. No changes made." }
        return ok == true
    }

    package func send(_ access: DeliverySummary.Access) async {
        guard !busy else { return }
        busy = true
        defer { busy = false }
        guard await authorize("Send \(access.label) to Mac \(access.device.uuidString.prefix(8))") else { return }
        edit { try $0.send(access.id, remove: false, endpoint: endpoint, now: now) }
    }

    package func replace(_ source: UUID, value: String, approved: Set<UUID>) async {
        guard !busy else { return }
        busy = true
        defer { busy = false }
        guard await authorize("Replace this setup token and send it to \(approved.count) approved Macs") else { return }
        edit { try $0.replace(source, value: value, approved: approved, endpoint: endpoint, now: now) }
    }

    package func run(_ id: UUID, binary: String, prompt: String) async -> String? {
        guard !synthetic, !busy else { return nil }
        busy = true
        defer { busy = false }
        issue = nil
        guard await authorize("Use the selected setup token for one Claude Code prompt") else { return nil }
        do {
            let state = try store.read().state
            guard state.identity.active, let value = state.selection(id),
                  DeliveryState.valid(value, endpoint) else { throw SharingError.stale }
            do {
                return try await Task.detached {
                    try ClaudeTurn(binary: binary, mode: .live).run(token: value, prompt: prompt)
                }.value
            } catch ClaudeTurn.Failure.rejected {
                edit { try $0.reject(id, matching: value) }
                throw SharingError.refused
            } catch { throw SharingError.unavailable }
        } catch { show(error); return nil }
    }
}
