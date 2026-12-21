import Foundation

/// Only these projections may be retained by the UI. They deliberately omit
/// tokens, packet contents and private keys.
package struct VaultSummary {
    package struct Device: Identifiable {
        package let id: String
        package let name: String
    }
    package struct Account: Identifiable {
        package let id: UUID
        package let name: String
        package let from: String?
        package let rejected: Bool
    }
    package struct Access: Identifiable {
        package let id: UUID
        package let source: UUID
        package let peer: String
        package let phase: Phase
    }
    package enum Phase: String, Codable {
        case offered, approved, sent, delivered, removing, removed
    }
    package let devices: [Device]
    package let accounts: [Account]
    package let outgoing: [Access]
}

private struct Source: Codable {
    let id: UUID
    let name: String
    var token: String
    var rejected = false
}

private struct Grant: Codable {
    let id: UUID
    let peer: String
    let source: UUID
    let name: String
    let outgoing: Bool
    var phase: VaultSummary.Phase
    var revision: UInt64 = 0
    var token: String?
    var rejected = false
}

private struct VaultData: Codable {
    var devices: [TrustedPair] = []
    var sources: [Source] = []
    var grants: [Grant] = []

    func device(_ id: String) throws -> TrustedPair {
        guard let device = devices.first(where: { $0.id == id }) else { throw SharingError.stale }
        return device
    }

    func summary() throws -> VaultSummary {
        var accounts = sources.map { VaultSummary.Account(id: $0.id, name: $0.name, from: nil, rejected: $0.rejected) }
        for grant in grants where !grant.outgoing && grant.phase == .delivered {
            accounts.append(.init(id: grant.id, name: grant.name, from: try device(grant.peer).name, rejected: grant.rejected))
        }
        return VaultSummary(
            devices: devices.map { .init(id: $0.id, name: $0.name) }, accounts: accounts,
            outgoing: grants.filter(\.outgoing).map { .init(id: $0.id, source: $0.source, peer: $0.peer, phase: $0.phase) }
        )
    }
}

private struct Packet: Codable {
    enum Action: String, Codable { case offer, approve, install, received, remove, removed }
    let action: Action
    let grant: UUID
    let source: UUID
    let name: String
    let revision: UInt64
    let issued: Date
    let token: String?

    init(_ action: Action, _ access: Grant, _ date: Date, token: String? = nil) {
        self.action = action
        grant = access.id
        source = access.source
        name = access.name
        revision = access.revision
        issued = date
        self.token = token
    }

    func seal(to peer: TrustedPair) throws -> String {
        let encoded = try peer.seal(JSONEncoder().encode(self), purpose: "grant")
        return "LL1." + peer.id + "." + encoded
    }
}

package final class SharingVault {
    package let synthetic: Bool
    private let store: VaultStorage
    private let lock = NSLock()
    private let validateAccess: @Sendable () throws -> Void

    package convenience init(
        namespace: String, group: String?, synthetic: Bool, validateAccess: @escaping @Sendable () throws -> Void = {}
    ) {
        self.init(store: SharingKeychain(namespace: namespace, group: group, synthetic: synthetic),
                  synthetic: synthetic, validateAccess: validateAccess)
    }

    init(store: VaultStorage, synthetic: Bool, validateAccess: @escaping @Sendable () throws -> Void = {}) {
        self.validateAccess = validateAccess
        self.store = store
        self.synthetic = synthetic
    }

    private func read() throws -> (VaultData, Data?) {
        try validateAccess()
        guard let item = try store.read() else { return (VaultData(), nil) }
        guard let data = try? PropertyListDecoder().decode(VaultData.self, from: item.data),
              data.devices.allSatisfy({ $0.context.count == 32 && $0.secret.count == 32 && $0.peer.count == 32 }),
              data.sources.allSatisfy({ valid($0.token) }),
              data.grants.allSatisfy({ $0.token.map(valid) ?? true }) else { throw SharingError.locked }
        return (data, item.revision)
    }

    /// Nothing leaves this transaction, including an acknowledgement, before
    /// Keychain has committed the new credential and revision together.
    private func edit<T>(_ body: (inout VaultData) throws -> T) throws -> T {
        lock.lock()
        defer { lock.unlock() }
        var (vault, revision) = try read()
        let result = try body(&vault)
        let encoder = PropertyListEncoder()
        encoder.outputFormat = .binary
        try validateAccess()
        try store.commit(encoder.encode(vault), replacing: revision)
        return result
    }

    private func valid(_ token: String) -> Bool {
        if synthetic { return SyntheticToken.allCases.contains { $0.value == token } }
        return ClaudeTurn.isPlausible(token) && !token.hasPrefix(SyntheticToken.prefix)
    }

    private func validName(_ name: String) -> Bool {
        name.wholeMatch(of: #/[A-Za-z0-9][A-Za-z0-9 ._-]{0,31}/#) != nil
            && !name.lowercased().contains("sk-ant-") && !name.hasSuffix(" ")
    }

    package func summary() throws -> VaultSummary { try read().0.summary() }

    package func pair(_ request: PairingRequest, proof: String, name: String, now: Date = Date()) throws {
        var peer = try request.finish(proof, synthetic: synthetic, now: now)
        try edit { vault in
            guard validName(name), !vault.devices.contains(where: {
                $0.id == peer.id || $0.name.lowercased() == name.lowercased()
            }) else { throw SharingError.invalid }
            peer.name = name
            vault.devices.append(peer)
        }
        request.consume()
    }

    package func forget(_ peer: String) throws {
        try edit { vault in
            _ = try vault.device(peer)
            vault.devices.removeAll { $0.id == peer }
            vault.grants.removeAll { $0.peer == peer }
        }
    }

    @discardableResult
    package func save(name: String, token: String, replacing existing: UUID? = nil) throws -> UUID {
        try edit { vault in
            guard validName(name), valid(token) else { throw SharingError.invalid }
            if let existing {
                guard let i = vault.sources.firstIndex(where: { $0.id == existing && $0.name == name }) else {
                    throw SharingError.stale
                }
                vault.sources[i].token = token
                vault.sources[i].rejected = false
                for index in vault.grants.indices where vault.grants[index].outgoing && vault.grants[index].source == existing {
                    if [.delivered, .sent].contains(vault.grants[index].phase) { vault.grants[index].phase = .approved }
                }
                return existing
            }
            guard !vault.sources.contains(where: { $0.name.lowercased() == name.lowercased() }) else {
                throw SharingError.invalid
            }
            let id = UUID()
            vault.sources.append(Source(id: id, name: name, token: token))
            return id
        }
    }

    package func deleteLocal(_ source: UUID) throws {
        try edit { vault in
            guard !vault.grants.contains(where: { $0.outgoing && $0.source == source }) else { throw SharingError.stale }
            vault.sources.removeAll { $0.id == source }
        }
    }

    /// Creating the offer sends only a label. A new grant always requires the
    /// other Mac to explicitly accept before the sender can encrypt a token.
    package func offer(source: UUID, to peer: String, now: Date = Date()) throws -> String {
        try edit { vault in
            let device = try vault.device(peer)
            guard let account = vault.sources.first(where: { $0.id == source && !$0.rejected }) else { throw SharingError.stale }
            if let old = vault.grants.first(where: { $0.outgoing && $0.source == source && $0.peer == peer }) {
                guard old.phase == .offered else { throw SharingError.stale }
                return try Packet(.offer, old, now).seal(to: device)
            }
            let grant = Grant(id: UUID(), peer: peer, source: source, name: account.name, outgoing: true, phase: .offered)
            vault.grants.append(grant)
            return try Packet(.offer, grant, now).seal(to: device)
        }
    }

    package func send(_ grantID: UUID, removing: Bool = false, now: Date = Date()) throws -> String {
        try edit { vault in
            guard let i = vault.grants.firstIndex(where: { $0.id == grantID && $0.outgoing }) else { throw SharingError.stale }
            var access = vault.grants[i]
            let device = try vault.device(access.peer)
            let token: String?
            if removing {
                access.phase = .removing
                token = nil
            } else {
                guard [.approved, .sent, .delivered].contains(access.phase),
                      let account = vault.sources.first(where: { $0.id == access.source && !$0.rejected }) else {
                    throw SharingError.stale
                }
                access.phase = .sent
                token = account.token
            }
            guard access.revision < UInt64.max else { throw SharingError.stale }
            access.revision += 1
            vault.grants[i] = access
            return try Packet(removing ? .remove : .install, access, now, token: token).seal(to: device)
        }
    }

    private func decode(_ text: String, in vault: VaultData, now: Date) throws -> (TrustedPair, Packet) {
        guard text.utf8.count < 12_100 else { throw SharingError.invalid }
        let fields = text.components(separatedBy: ".")
        guard fields.count == 3, fields[0] == "LL1" else { throw SharingError.invalid }
        let peer = try vault.device(fields[1])
        let data = try peer.open(fields[2], purpose: "grant")
        let packet = try JSONDecoder().decode(Packet.self, from: data)
        guard validName(packet.name), packet.action == .install ? packet.token.map(valid) == true : packet.token == nil
        else { throw SharingError.invalid }
        if packet.action != .remove && !(-60..<600).contains(now.timeIntervalSince(packet.issued)) {
            throw SharingError.expired
        }
        return (peer, packet)
    }

    package func preview(_ text: String, now: Date = Date()) throws -> String {
        let (peer, packet) = try decode(text, in: read().0, now: now)
        let description: String
        switch packet.action {
        case .offer: description = "Accept access to"
        case .approve: description = "Confirm permission to share"
        case .install: description = "Store the latest token for"
        case .remove: description = "Remove access to"
        case .received, .removed: description = "Confirm receipt for"
        }
        return "\(description) “\(packet.name)” with \(peer.name)?"
    }

    /// Confirming the preview processes the exact same ciphertext. All trust
    /// and revision checks run again against the current Keychain record.
    package func receive(_ text: String, now: Date = Date()) throws -> String? {
        try edit { vault in
            let (peer, packet) = try decode(text, in: vault, now: now)
            let fromIssuer = [.offer, .install, .remove].contains(packet.action)
            if !vault.grants.contains(where: { $0.id == packet.grant }) {
                guard packet.action == .offer || packet.action == .remove,
                      !vault.sources.contains(where: { $0.id == packet.grant }) else { throw SharingError.stale }
                vault.grants.append(Grant(id: packet.grant, peer: peer.id, source: packet.source,
                                          name: packet.name, outgoing: false, phase: .approved))
            }
            guard let i = vault.grants.firstIndex(where: { $0.id == packet.grant }) else { throw SharingError.stale }
            var grant = vault.grants[i]
            guard grant.peer == peer.id, grant.source == packet.source, grant.name == packet.name,
                  grant.outgoing != fromIssuer else { throw SharingError.stale }

            let reply: Packet.Action?
            switch packet.action {
            case .offer:
                guard grant.phase == .approved, packet.revision == 0 else { throw SharingError.stale }
                reply = .approve
            case .approve:
                guard grant.phase == .offered, packet.revision == 0 else { throw SharingError.stale }
                grant.phase = .approved
                reply = nil
            case .install, .remove:
                guard packet.revision > grant.revision, grant.phase != .removed || packet.action == .remove else {
                    throw SharingError.stale
                }
                grant.revision = packet.revision
                grant.token = packet.token
                grant.rejected = false
                grant.phase = packet.action == .remove ? .removed : .delivered
                reply = packet.action == .remove ? .removed : .received
            case .received, .removed:
                guard grant.revision == packet.revision,
                      grant.phase == (packet.action == .removed ? .removing : .sent) else { throw SharingError.stale }
                grant.phase = packet.action == .removed ? .removed : .delivered
                reply = nil
            }
            if grant.outgoing && grant.phase == .removed {
                vault.grants.remove(at: i)
            } else {
                vault.grants[i] = grant
            }
            return try reply.map { try Packet($0, grant, now).seal(to: peer) }
        }
    }

    func selected(_ id: UUID) throws -> String {
        let vault = try read().0
        if let account = vault.sources.first(where: { $0.id == id && !$0.rejected }) { return account.token }
        guard let grant = vault.grants.first(where: { $0.id == id && !$0.outgoing && !$0.rejected && $0.phase == .delivered }),
              let token = grant.token else { throw SharingError.stale }
        _ = try vault.device(grant.peer)
        return token
    }

    package func run(_ id: UUID, binary: String, prompt: String) throws -> String {
        guard !synthetic else { throw SharingError.invalid }
        let turn = try ClaudeTurn(binary: binary, mode: .live)
        let token = try selected(id)
        do {
            return try turn.run(token: token, prompt: prompt)
        } catch ClaudeTurn.Failure.rejected {
            try edit { vault in
                if let i = vault.sources.firstIndex(where: { $0.id == id && $0.token == token }) {
                    vault.sources[i].rejected = true
                }
                if let i = vault.grants.firstIndex(where: { $0.id == id && !$0.outgoing && $0.token == token }) {
                    vault.grants[i].rejected = true
                }
            }
            throw SharingError.refused
        }
    }
}
