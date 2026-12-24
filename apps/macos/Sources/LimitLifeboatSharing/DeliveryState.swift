import CryptoKit
import Foundation

// Stored only in the encrypted LL2 snapshot. LL1 codes are never accepted.
struct DeliveryState: Codable {
    static let week = 7 * 86400
    var identity = DeviceIdentity()
    var devices: [UUID] = []
    var pairs: [Link] = []
    var tokens: [Token] = []
    var grants: [Grant] = []
    var queue: [Pending] = []
    var ack: [UUID] = []
    var cancel: [UUID] = []
    var cursor = 0

    struct Link: Codable {
        let id: UUID
        let device: UUID
        let started: Int
        let initiated: Bool
        var secret: Data?
        var remote: Data?
        var confirmed = false
        var proved = false
        var submitted = false
        var trusted: Bool { confirmed && proved && submitted }
    }

    struct Token: Codable {
        var id = UUID()
        let label: String
        var value: String
        var rejected = false
    }

    struct Grant: Codable {
        let id: UUID
        let source: UUID
        let label: String
        let pair: UUID
        let outgoing: Bool
        var phase: DeliveryPhase
        var revision: UInt64 = 0
        var expires: Int
        var value: String?
        var rejected = false
        var message: UUID?
        var received: Data?
        var receipt: Envelope?
    }

    struct Pending: Codable {
        let envelope: Envelope
        var grant: UUID?
        var retryAt = 0
    }

    struct Payload: Codable {
        enum Action: String, Codable { case offer, accept, install, remove, installed, removed }
        let action: Action
        let grant: UUID
        let source: UUID
        let label: String
        let revision: UInt64
        let token: String?
        let replyingTo: UUID?

        init(_ action: Action, _ link: Grant, token: String? = nil, replyingTo: UUID? = nil) {
            self.action = action
            grant = link.id
            source = link.source
            label = link.label
            revision = link.revision
            self.token = token
            self.replyingTo = replyingTo
        }
    }

    func link(_ id: UUID) throws -> Link {
        guard let link = pairs.first(where: { $0.id == id }) else { throw SharingError.stale }
        return link
    }

    // All fields have fixed, canonical boundaries (length-prefixed UTF-8).
    // The invitation ID and both ephemeral keys are fresh for each pairing.
    func keys(_ peer: Link, _ endpoint: RelayEndpoint) throws -> TrustedPair {
        guard let local = peer.secret, let remote = peer.remote, let owner = identity.account,
              remote.count == 32 else { throw SharingError.stale }
        let key = try Curve25519.KeyAgreement.PrivateKey(rawRepresentation: local)
        let pub = key.publicKey.rawRepresentation
        guard remote != pub else { throw SharingError.invalid }
        let left = peer.initiated ? identity.id : peer.device
        let right = peer.initiated ? peer.device : identity.id
        let fields = ["LL2", endpoint.origin, endpoint.mode, owner.uuidString, peer.id.uuidString,
                      String(peer.started), left.uuidString, right.uuidString,
                      (peer.initiated ? pub : remote).base64EncodedString(),
                      (peer.initiated ? remote : pub).base64EncodedString()]
        let bytes = Data(fields.map { "\($0.utf8.count):\($0)" }.joined().utf8)
        return TrustedPair(secret: local, peer: remote, context: Data(SHA256.hash(data: bytes)))
    }

    mutating func initiate(_ device: UUID, now: Int) throws {
        guard devices.contains(device), device != identity.id, !pairs.contains(where: { $0.device == device })
        else { throw SharingError.stale }
        let key = Curve25519.KeyAgreement.PrivateKey()
        let peer = Link(id: UUID(), device: device, started: now, initiated: true, secret: key.rawRepresentation)
        pairs.append(peer)
        enqueueKey(peer, key: key, now: now)
    }

    private mutating func enqueueKey(_ peer: Link, key: Curve25519.KeyAgreement.PrivateKey, now: Int) {
        let msg = Envelope(id: UUID(), from: identity.id, to: peer.device, pair: peer.id,
                           kind: peer.initiated ? .hello : .reply, created: now,
                           body: key.publicKey.rawRepresentation.base64EncodedString())
        queue.append(Pending(envelope: msg))
    }

    mutating func answer(_ id: UUID, now: Int) throws {
        guard let i = pairs.firstIndex(where: { $0.id == id && !$0.initiated && $0.secret == nil }),
              pairs[i].started + 600 > now else { throw SharingError.expired }
        let key = Curve25519.KeyAgreement.PrivateKey()
        pairs[i].secret = key.rawRepresentation
        enqueueKey(pairs[i], key: key, now: now)
    }

    mutating func confirm(_ id: UUID, code: String, endpoint: RelayEndpoint, now: Int) throws {
        guard let i = pairs.firstIndex(where: { $0.id == id && !$0.confirmed }), pairs[i].started + 600 > now
        else { throw SharingError.expired }
        let pair = try keys(pairs[i], endpoint)
        guard code == pair.id else { throw SharingError.invalid }
        var msg = Envelope(id: UUID(), from: identity.id, to: pairs[i].device, pair: id,
                           kind: .proof, created: now, body: "")
        msg.body = try pair.seal(Data("confirm".utf8), purpose: msg.purpose)
        queue.append(Pending(envelope: msg))
        pairs[i].confirmed = true
    }

    mutating func forget(_ id: UUID) throws {
        guard !grants.contains(where: { $0.pair == id && $0.outgoing && $0.phase != .removed }) else {
            throw SharingError.stale
        }
        pairs.removeAll { $0.id == id }
        grants.removeAll { $0.pair == id }
        cancel.append(contentsOf: queue.filter { $0.envelope.pair == id }.map(\.envelope.id))
        queue.removeAll { $0.envelope.pair == id }
    }

    static func valid(_ value: String, _ endpoint: RelayEndpoint) -> Bool {
        if endpoint.synthetic { return SyntheticToken.allCases.contains { $0.value == value } }
        return ClaudeTurn.isPlausible(value) && !value.hasPrefix(SyntheticToken.prefix)
    }

    static func validLabel(_ label: String) -> Bool {
        label.wholeMatch(of: #/[A-Za-z0-9][A-Za-z0-9 ._-]{0,31}/#) != nil &&
            !label.lowercased().contains("sk-ant-") && !label.hasSuffix(" ")
    }

    mutating func save(label: String, value: String, endpoint: RelayEndpoint) throws {
        guard Self.validLabel(label), Self.valid(value, endpoint),
              !tokens.contains(where: { $0.label.lowercased() == label.lowercased() }) else { throw SharingError.invalid }
        tokens.append(Token(label: label, value: value))
    }

    mutating func delete(_ id: UUID) throws {
        guard !grants.contains(where: { $0.outgoing && $0.source == id && $0.phase != .removed }) else {
            throw SharingError.stale
        }
        tokens.removeAll { $0.id == id }
    }

    private func seal(_ payload: Payload, to peer: Link, endpoint: RelayEndpoint, now: Int) throws -> Envelope {
        guard peer.trusted else { throw SharingError.stale }
        var msg = Envelope(id: UUID(), from: identity.id, to: peer.device, pair: peer.id,
                           kind: .data, created: now, body: "")
        msg.body = try keys(peer, endpoint).seal(JSONEncoder().encode(payload), purpose: msg.purpose)
        guard msg.body.utf8.count <= 12000 else { throw SharingError.full }
        return msg
    }

    mutating func offer(_ source: UUID, to pair: UUID, endpoint: RelayEndpoint, now: Int) throws {
        guard let token = tokens.first(where: { $0.id == source && !$0.rejected }),
              !grants.contains(where: { $0.outgoing && $0.source == source && $0.pair == pair && $0.phase != .removed })
        else { throw SharingError.stale }
        var grant = Grant(id: UUID(), source: source, label: token.label, pair: pair, outgoing: true,
                          phase: .offer, expires: now + 600)
        let msg = try seal(Payload(.offer, grant), to: link(pair), endpoint: endpoint, now: now)
        grant.message = msg.id
        grants.append(grant)
        queue.append(Pending(envelope: msg, grant: grant.id))
    }

    mutating func accept(_ id: UUID, endpoint: RelayEndpoint, now: Int) throws {
        guard let i = grants.firstIndex(where: { $0.id == id && !$0.outgoing && $0.phase == .offer }),
              grants[i].expires > now else { throw SharingError.expired }
        let grant = grants[i]
        let msg = try seal(Payload(.accept, grant, replyingTo: grant.message), to: link(grant.pair),
                           endpoint: endpoint, now: now)
        grants[i].phase = .approved
        grants[i].receipt = msg
        queue.append(Pending(envelope: msg))
    }

    // Replacements and their approved destinations are committed atomically.
    // No new device can join an approval while local authentication is in flight.
    mutating func replace(_ source: UUID, value: String, approved: Set<UUID>,
                          endpoint: RelayEndpoint, now: Int) throws {
        guard let i = tokens.firstIndex(where: { $0.id == source }), Self.valid(value, endpoint)
        else { throw SharingError.invalid }
        tokens[i].value = value
        tokens[i].rejected = false
        let current = grants.filter { $0.source == source && $0.outgoing && ![.offer, .removed, .removing].contains($0.phase) }
        guard approved == Set(current.map(\.id)) else { throw SharingError.changed }
        for id in approved { try send(id, remove: false, endpoint: endpoint, now: now) }
    }

    private mutating func supersede(_ id: UUID) {
        cancel.append(contentsOf: queue.filter { $0.grant == id }.map(\.envelope.id))
        queue.removeAll { $0.grant == id }
    }

    mutating func send(_ id: UUID, remove: Bool, endpoint: RelayEndpoint, now: Int) throws {
        guard let i = grants.firstIndex(where: { $0.id == id && $0.outgoing }),
              grants[i].revision < UInt64.max, grants[i].phase != .removed else { throw SharingError.stale }
        var grant = grants[i]
        let token: String?
        if remove {
            token = nil
        } else {
            guard [.approved, .expired, .delivered].contains(grant.phase) ||
                    ([.waiting, .queued].contains(grant.phase) && grant.revision > 0),
                  let source = tokens.first(where: { $0.id == grant.source && !$0.rejected }),
                  Self.valid(source.value, endpoint) else { throw SharingError.stale }
            token = source.value
        }
        grant.revision += 1
        grant.phase = remove ? .removing : .queued
        grant.expires = now + Self.week
        let msg = try seal(Payload(remove ? .remove : .install, grant, token: token),
                           to: link(grant.pair), endpoint: endpoint, now: now)
        grant.message = msg.id
        supersede(id)
        grants[i] = grant
        queue.append(Pending(envelope: msg, grant: id))
    }
}

extension DeliveryState {
    mutating func receive(_ msg: Envelope, endpoint: RelayEndpoint, now: Int) throws {
        guard msg.to == identity.id, msg.from != identity.id, msg.created <= now + 60,
              msg.created > 0, msg.body.utf8.count <= 12000 else { throw SharingError.invalid }
        if msg.kind == .hello {
            guard now < msg.created + 600, devices.contains(msg.from),
                  !pairs.contains(where: { $0.id == msg.pair || $0.device == msg.from }),
                  let remote = Data(base64Encoded: msg.body), remote.count == 32,
                  remote.base64EncodedString() == msg.body else { throw SharingError.stale }
            pairs.append(Link(id: msg.pair, device: msg.from, started: msg.created,
                              initiated: false, remote: remote))
            return
        }
        guard let i = pairs.firstIndex(where: { $0.id == msg.pair && $0.device == msg.from })
        else { throw SharingError.stale }
        let peer = pairs[i]
        switch msg.kind {
        case .hello: throw SharingError.invalid
        case .reply:
            guard peer.initiated, peer.remote == nil, peer.started + 600 > now,
                  let remote = Data(base64Encoded: msg.body), remote.count == 32,
                  remote.base64EncodedString() == msg.body else { throw SharingError.stale }
            pairs[i].remote = remote
        case .proof:
            guard !peer.proved, peer.started + 600 > now,
                  try keys(peer, endpoint).open(msg.body, purpose: msg.purpose) == Data("confirm".utf8)
            else { throw SharingError.stale }
            pairs[i].proved = true
        case .data:
            guard peer.trusted else { throw SharingError.stale }
            let raw = try keys(peer, endpoint).open(msg.body, purpose: msg.purpose)
            let packet = try JSONDecoder().decode(Payload.self, from: raw)
            try apply(packet, message: msg, peer: peer, endpoint: endpoint, now: now)
        }
    }

    private mutating func apply(_ packet: Payload, message: Envelope, peer: Link,
                                endpoint: RelayEndpoint, now: Int) throws {
        let action = packet.action
        let fromIssuer = [.offer, .install, .remove].contains(action)
        guard Self.validLabel(packet.label), (action == .install) == (packet.token != nil),
              fromIssuer == (packet.replyingTo == nil) else { throw SharingError.invalid }
        let digest = Data(SHA256.hash(data: Data(message.body.utf8)))
        let position = grants.firstIndex { $0.id == packet.grant }
        var grant: Grant
        if let position {
            grant = grants[position]
            guard grant.pair == peer.id, grant.source == packet.source, grant.label == packet.label,
                  grant.outgoing != fromIssuer else { throw SharingError.invalid }
            if fromIssuer && grant.message == message.id {
                guard grant.received == digest else { throw SharingError.invalid }
                if let cached = grant.receipt, !queue.contains(where: { $0.envelope.id == cached.id }),
                   cached.created + Self.week > now {
                    queue.append(Pending(envelope: cached))
                }
                return
            }
        } else {
            guard action == .offer || action == .remove, !tokens.contains(where: { $0.id == packet.grant })
            else { throw SharingError.stale }
            grant = Grant(id: packet.grant, source: packet.source, label: packet.label, pair: peer.id,
                          outgoing: false, phase: .offer, expires: message.created + 600)
        }
        switch action {
        case .offer:
            guard position == nil, packet.revision == 0, grant.expires > now else { throw SharingError.expired }
        case .install, .remove:
            guard packet.revision > grant.revision else { throw SharingError.stale }
            if action == .install {
                guard [.approved, .delivered].contains(grant.phase), message.created + Self.week > now,
                      let token = packet.token, Self.valid(token, endpoint) else { throw SharingError.invalid }
            }
            grant.value = packet.token
            grant.rejected = false
            grant.phase = action == .remove ? .removed : .delivered
            grant.revision = packet.revision
            let reply = Payload(action == .remove ? .removed : .installed, grant, replyingTo: message.id)
            let receipt = try seal(reply, to: peer, endpoint: endpoint, now: now)
            grant.receipt = receipt
            queue.append(Pending(envelope: receipt))
        case .accept, .installed, .removed:
            guard grant.message == packet.replyingTo && grant.revision == packet.revision else {
                throw SharingError.stale
            }
            switch (action, grant.phase) {
            case (.accept, .offer) where grant.expires > now: grant.phase = .approved
            case (.installed, .waiting), (.installed, .queued), (.installed, .expired): grant.phase = .delivered
            case (.removed, .removing): grant.phase = .removed
            default: throw SharingError.stale
            }
            supersede(grant.id)
        }
        if fromIssuer {
            grant.message = message.id
            grant.received = digest
        }
        if let position { grants[position] = grant } else { grants.append(grant) }
    }

    mutating func expire(at now: Int, endpoint: RelayEndpoint) throws {
        for peer in pairs where !peer.trusted && peer.started + 600 <= now { try forget(peer.id) }
        for i in grants.indices where grants[i].expires <= now {
            let grant = grants[i]
            switch grant.phase {
            case .offer:
                supersede(grant.id)
                grants[i].phase = .removed
            case .queued, .waiting:
                supersede(grant.id)
                grants[i].phase = .expired
            case .removing:
                try send(grant.id, remove: true, endpoint: endpoint, now: now)
            default: break
            }
        }
        queue.removeAll { $0.envelope.created + ($0.envelope.kind == .data ? Self.week : 600) <= now }
    }

    func batch(now: Int) -> Exchange {
        Exchange(put: Array(queue.lazy.filter { $0.retryAt <= now }.prefix(16).map(\.envelope)),
                 ack: Array(ack.prefix(32)), cancel: Array(cancel.prefix(32)), cursor: cursor)
    }

    // The caller commits this entire edit before sending another request.
    // A dropped HTTP response leaves the original outbox intact for replay.
    mutating func commit(_ sent: Exchange, reply: Reply, endpoint: RelayEndpoint, now: Int) throws {
        guard let account = identity.account, identity.active, reply.account == account,
              let roster = reply.devices, let messages = reply.messages, let next = reply.cursor, next >= 0,
              messages.count <= 24, roster.count <= 512 else { throw RelayFailure.refused }
        devices = roster
        cursor = next
        ack.removeAll { sent.ack.contains($0) }
        cancel.removeAll { sent.cancel.contains($0) }
        for message in sent.put {
            guard let i = queue.firstIndex(where: { $0.envelope == message }) else { continue }
            if message.kind == .proof, let p = pairs.firstIndex(where: { $0.id == message.pair }) {
                pairs[p].submitted = true
            }
            if let grant = queue[i].grant, let j = grants.firstIndex(where: { $0.id == grant }) {
                if grants[j].phase == .queued { grants[j].phase = .waiting }
                queue[i].retryAt = now + 300
            } else {
                queue.remove(at: i)
            }
        }
        for message in messages {
            // Handshakes can arrive on the next page. Keep these packets in
            // the mailbox until the proof can be verified or the pair expires.
            if let peer = pairs.first(where: { $0.id == message.pair && $0.device == message.from }),
               !peer.trusted && ((message.kind == .proof && peer.remote == nil) || message.kind == .data) {
                continue
            }
            do {
                try receive(message, endpoint: endpoint, now: now)
            } catch {
                // Invalid authenticated content, junk and old revisions
                // produce no delivery receipt and cannot poison the queue.
                if error as? SharingError == .locked { throw error }
            }
            if !ack.contains(message.id) { ack.append(message.id) }
        }
    }
}

package enum DeliveryPhase: String, Codable {
    case offer, approved, queued, waiting, delivered, removing, removed, expired
}

extension DeliveryState {
    func needsExpiry(at now: Int) -> Bool {
        pairs.contains { !$0.trusted && $0.started + 600 <= now } ||
        grants.contains { [.offer, .queued, .waiting, .removing].contains($0.phase) && $0.expires <= now } ||
        queue.contains { $0.envelope.created + ($0.envelope.kind == .data ? Self.week : 600) <= now }
    }

    func selection(_ id: UUID) -> String? {
        if let source = tokens.first(where: { $0.id == id && !$0.rejected }) { return source.value }
        return grants.first { !$0.outgoing && $0.id == id && !$0.rejected && $0.phase == .delivered }?.value
    }

    mutating func reject(_ id: UUID, matching value: String) throws {
        guard selection(id) == value else { throw SharingError.changed }
        if let i = tokens.firstIndex(where: { $0.id == id }) { tokens[i].rejected = true }
        else if let i = grants.firstIndex(where: { $0.id == id }) { grants[i].rejected = true }
    }
}
