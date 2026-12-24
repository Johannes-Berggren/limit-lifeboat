import Foundation
import XCTest
@testable import LimitLifeboatSharing

final class DeliveryTests: XCTestCase {
    private let now = 100000
    private let endpoint = try! RelayEndpoint(origin: "https://example.test", synthetic: true)
    private let sample = SyntheticToken.personal.value
    private let replacement = SyntheticToken.team.value

    private final class Storage: VaultStorage {
        var current: (data: Data, revision: Data)?
        var locked = false
        func read() throws -> (data: Data, revision: Data)? { current }
        func commit(_ data: Data, replacing revision: Data?) throws {
            guard !locked else { throw SharingError.locked }
            guard revision == current?.revision else { throw SharingError.changed }
            current = (data, Data(UUID().uuidString.utf8))
        }
    }

    private func vault(_ keychain: Storage = Storage()) -> DeliveryStore {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        addTeardownBlock { try? FileManager.default.removeItem(at: directory) }
        return DeliveryStore(directory: directory, keychain: keychain, validate: {})
    }

    func testProtectedSnapshotAndConcurrentWriter() throws {
        let keychain = Storage()
        let store = vault(keychain)
        let first = try store.edit { state in
            try state.save(label: "SecretLabel", value: sample, endpoint: endpoint)
            return state.identity
        }
        let snapshot = try store.read()
        XCTAssertEqual(snapshot.state.identity.id, first.id)
        XCTAssertEqual(snapshot.state.identity.secret, first.secret)
        let file = store.directory.appendingPathComponent(try XCTUnwrap(snapshot.id).uuidString + ".sealed")
        let sealed = try Data(contentsOf: file)
        for text in ["SecretLabel", sample, first.secret.base64EncodedString()] {
            XCTAssertNil(sealed.range(of: Data(text.utf8)))
            XCTAssertNil(keychain.current?.data.range(of: Data(text.utf8)))
        }
        keychain.locked = true
        XCTAssertThrowsError(try store.edit { $0.tokens = [] })
        XCTAssertEqual(try store.read().state.tokens.count, 1)
        keychain.locked = false
        XCTAssertThrowsError(try store.edit { older in
            older.tokens = []
            try store.edit { $0.identity.account = UUID() }
        })
        let latest = try store.read()
        XCTAssertEqual(latest.state.tokens.count, 1)
        XCTAssertNotNil(latest.state.identity.account)
        let current = store.directory.appendingPathComponent(try XCTUnwrap(latest.id).uuidString + ".sealed")
        try sealed.write(to: current)
        XCTAssertThrowsError(try store.read())
    }

    private func approved() throws -> (DeliveryState, DeliveryState) {
        var a = DeliveryState(), b = DeliveryState()
        a.identity.active = true
        b.identity.active = true
        a.identity.account = UUID()
        b.identity.account = a.identity.account
        a.devices = [b.identity.id]
        b.devices = [a.identity.id]
        try a.initiate(b.identity.id, now: now)
        func next(_ state: inout DeliveryState) throws -> Envelope {
            let envelope = try XCTUnwrap(state.queue.first).envelope
            if envelope.kind == .proof {
                let reply = Reply(account: state.identity.account, devices: state.devices, messages: [], cursor: 0)
                try state.commit(Exchange(put: [envelope]), reply: reply, endpoint: endpoint, now: now)
            } else {
                state.queue.removeFirst()
            }
            return envelope
        }
        try b.receive(next(&a), endpoint: endpoint, now: now)
        let peer = try XCTUnwrap(a.pairs.first).id
        try b.answer(peer, now: now)
        try a.receive(next(&b), endpoint: endpoint, now: now)
        let code = try a.keys(a.link(peer), endpoint).id
        XCTAssertThrowsError(try b.confirm(peer, code: "mismatch", endpoint: endpoint, now: now))
        try b.confirm(peer, code: code, endpoint: endpoint, now: now)
        let proof = try next(&b)
        let other = try RelayEndpoint(origin: endpoint.origin, synthetic: false)
        XCTAssertThrowsError(try a.receive(proof, endpoint: other, now: now))
        XCTAssertThrowsError(try a.receive(proof, endpoint: endpoint, now: now + 600))
        try a.receive(proof, endpoint: endpoint, now: now)
        try a.save(label: "Trip", value: sample, endpoint: endpoint)
        let source = try XCTUnwrap(a.tokens.first).id
        XCTAssertThrowsError(try a.offer(source, to: peer, endpoint: endpoint, now: now))
        try a.confirm(peer, code: code, endpoint: endpoint, now: now)
        try b.receive(next(&a), endpoint: endpoint, now: now)
        try a.offer(source, to: peer, endpoint: endpoint, now: now)
        let id = try XCTUnwrap(a.grants.first).id
        XCTAssertThrowsError(try a.send(id, remove: false, endpoint: endpoint, now: now))
        try b.receive(next(&a), endpoint: endpoint, now: now)
        XCTAssertNil(b.selection(id))
        try b.accept(id, endpoint: endpoint, now: now)
        try a.receive(next(&b), endpoint: endpoint, now: now)
        XCTAssertEqual(a.grants.first?.phase, .approved)
        return (a, b)
    }

    func testReorderingDuplicateReceiptAndTerminalRemoval() throws {
        var (a, b) = try approved()
        let grant = try XCTUnwrap(a.grants.first)
        try a.send(grant.id, remove: false, endpoint: endpoint, now: now)
        let first = try XCTUnwrap(a.queue.first).envelope
        XCTAssertThrowsError(try b.receive(first, endpoint: endpoint, now: now + DeliveryState.week))
        try b.receive(first, endpoint: endpoint, now: now)
        let receipt = try XCTUnwrap(b.queue.first).envelope
        b.queue = []
        try b.reject(grant.id, matching: sample)
        try b.receive(first, endpoint: endpoint, now: now)
        XCTAssertEqual(b.queue.map(\.envelope), [receipt])
        XCTAssertNil(b.selection(grant.id))
        let store = vault()
        try store.edit { $0 = a }
        XCTAssertThrowsError(try store.edit {
            try $0.replace(grant.source, value: replacement, approved: [], endpoint: endpoint, now: now)
        })
        XCTAssertEqual(try store.read().state.selection(grant.source), sample)
        try a.replace(grant.source, value: replacement, approved: [grant.id], endpoint: endpoint, now: now)
        XCTAssertThrowsError(try a.receive(receipt, endpoint: endpoint, now: now))
        let second = try XCTUnwrap(a.queue.first).envelope
        var changed = second
        changed.body = first.body
        XCTAssertThrowsError(try b.receive(changed, endpoint: endpoint, now: now))
        try b.receive(second, endpoint: endpoint, now: now)
        XCTAssertThrowsError(try b.receive(first, endpoint: endpoint, now: now))
        XCTAssertEqual(b.selection(grant.id), replacement)
        try a.send(grant.id, remove: true, endpoint: endpoint, now: now)
        let removal = try XCTUnwrap(a.queue.first).envelope
        try b.receive(removal, endpoint: endpoint, now: now + DeliveryState.week)
        XCTAssertThrowsError(try b.receive(second, endpoint: endpoint, now: now))
        XCTAssertNil(b.selection(grant.id))
        try a.expire(at: now + DeliveryState.week, endpoint: endpoint)
        XCTAssertEqual(a.grants.first?.phase, .removing)
        XCTAssertNotEqual(a.queue.first?.envelope.id, removal.id)
        XCTAssertThrowsError(try a.forget(grant.pair))
    }

    func testExpirationRequiresFreshApprovalAndModeIsolation() throws {
        var (a, _) = try approved()
        let grant = try XCTUnwrap(a.grants.first)
        try a.send(grant.id, remove: false, endpoint: endpoint, now: now)
        try a.expire(at: now + DeliveryState.week, endpoint: endpoint)
        XCTAssertEqual(a.grants.first?.phase, .expired)
        XCTAssertTrue(a.queue.isEmpty)
        XCTAssertThrowsError(try RelayEndpoint(origin: "http://localhost:8787", synthetic: false))
        XCTAssertThrowsError(try RelayEndpoint(origin: "http://example.test", synthetic: true))
        XCTAssertThrowsError(try RelayEndpoint(origin: "https://example.test/path", synthetic: true))
        XCTAssertThrowsError(try RelayEndpoint(origin: "https://user@example.test", synthetic: true))
        let other = try RelayEndpoint(origin: endpoint.origin, synthetic: false)
        XCTAssertFalse(DeliveryState.valid(sample, other))
        XCTAssertFalse(DeliveryState.valid("unrelated", endpoint))
    }

    func testThreeInstallationsWithPasskeyAndHTTPRelay() async throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("relay")
        let installed = FileManager.default.fileExists(atPath: root.appendingPathComponent("node_modules/@simplewebauthn/server").path)
        if !installed && ProcessInfo.processInfo.environment["REQUIRE_RELAY_TEST"] != "1" {
            throw XCTSkip("Install apps/relay dependencies to exercise the HTTP relay.")
        }
        let server = Process(), input = Pipe(), output = Pipe()
        server.executableURL = URL(fileURLWithPath: "/usr/bin/env")
        server.arguments = ["node", root.appendingPathComponent("test/fixture.mjs").path]
        server.environment = ["PATH": try XCTUnwrap(ProcessInfo.processInfo.environment["PATH"])]
        server.standardInput = input
        server.standardOutput = output
        try server.run()
        defer {
            try? input.fileHandleForWriting.close()
            if server.isRunning { server.terminate() }
            server.waitUntilExit()
        }
        func read() throws -> String {
            var line = Data()
            while line.count < 16_384 {
                guard let byte = try output.fileHandleForReading.read(upToCount: 1)?.first else { break }
                if byte == 10 { return String(decoding: line, as: UTF8.self) }
                line.append(byte)
            }
            throw RelayFailure.offline
        }
        let relay = try RelayEndpoint(origin: read(), synthetic: true)
        let transport = DeliveryTransport()
        let browser = URLSession(configuration: .ephemeral)
        defer { browser.invalidateAndCancel() }
        func post(_ path: String, _ body: [String: Any]) async throws -> [String: Any] {
            var request = URLRequest(url: try XCTUnwrap(URL(string: relay.origin + "/v2/" + path)), timeoutInterval: 10)
            request.httpMethod = "POST"
            request.setValue(relay.origin, forHTTPHeaderField: "Origin")
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.httpBody = try JSONSerialization.data(withJSONObject: body)
            let (data, response) = try await browser.data(for: request)
            let status = try XCTUnwrap(response as? HTTPURLResponse).statusCode
            guard status == 200 else {
                XCTFail("Passkey \(path) returned HTTP \(status)")
                throw RelayFailure.refused
            }
            return try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        }
        let time = Int(Date().timeIntervalSince1970)
        func enroll(_ store: DeliveryStore, _ action: String) async throws {
            let device = try store.edit { $0.identity }
            let start = try await transport.send(relay.request("start", identity: device, now: time))
            let flow = try XCTUnwrap(start.flow)
            let challenge = try await post("options", ["action": action, "flow": flow.uuidString])
            XCTAssertEqual(challenge["device"] as? String, device.id.uuidString)
            XCTAssertEqual(challenge["mode"] as? String, "sample")
            let options = try XCTUnwrap(challenge["options"] as? [String: Any])
            var line = try JSONSerialization.data(withJSONObject: options)
            line.append(10)
            try input.fileHandleForWriting.write(contentsOf: line)
            let result = try JSONSerialization.jsonObject(with: Data(read().utf8))
            let finish = try await post("finish", ["flow": flow.uuidString, "response": result])
            XCTAssertEqual(finish["verified"] as? Bool, true)
            let signed = try await transport.send(relay.request("poll", identity: device, flow: flow, now: time))
            try store.edit {
                $0.identity.active = true
                $0.identity.account = try XCTUnwrap(signed.account)
            }
        }
        func sync(_ store: DeliveryStore, drop: Bool = false) async throws {
            let state = try store.read().state
            let exchange = state.batch(now: time)
            let request = try relay.request("sync", identity: state.identity, exchange: exchange, now: time)
            for secret in [sample, replacement, "Trip", state.identity.secret.base64EncodedString()] {
                XCTAssertNil(request.httpBody?.range(of: Data(secret.utf8)))
            }
            let reply = try await transport.send(request)
            if !drop { try store.edit { try $0.commit(exchange, reply: reply, endpoint: relay, now: time) } }
        }
        let keychain = Storage()
        let a = vault(), b = vault(keychain)
        try await enroll(a, "create")
        try await enroll(b, "login")
        try await sync(a)
        let other = try b.read().state.identity.id
        try a.edit { try $0.initiate(other, now: time) }
        try await sync(a)
        try await sync(b)
        let peer = try XCTUnwrap(b.read().state.pairs.first).id
        let code = try b.edit {
            try $0.answer(peer, now: time)
            return try $0.keys($0.link(peer), relay).id
        }
        try b.edit { try $0.confirm(peer, code: code, endpoint: relay, now: time) }
        try await sync(b)
        try await sync(a)
        try a.edit { try $0.confirm(peer, code: code, endpoint: relay, now: time) }
        XCTAssertFalse(try a.read().state.link(peer).trusted)
        try await sync(a)
        let source = try a.edit {
            try $0.save(label: "Trip", value: sample, endpoint: relay)
            let id = try XCTUnwrap($0.tokens.first).id
            try $0.offer(id, to: peer, endpoint: relay, now: time)
            return id
        }
        try await sync(a)
        try await sync(b)
        let grant = try XCTUnwrap(b.read().state.grants.first).id
        try b.edit { try $0.accept(grant, endpoint: relay, now: time) }
        try await sync(b)
        try await sync(a)
        try a.edit { try $0.send(grant, remove: false, endpoint: relay, now: time) }
        let before = try a.read().state.queue.first?.envelope
        try await sync(a, drop: true)
        XCTAssertEqual(try a.read().state.queue.first?.envelope, before)
        try await sync(a)
        XCTAssertEqual(try a.read().state.grants.first?.phase, .waiting)
        keychain.locked = true
        do { try await sync(b); XCTFail("Locked write succeeded") } catch SharingError.locked {}
        XCTAssertNil(try b.read().state.selection(grant))
        XCTAssertTrue(try b.read().state.ack.isEmpty)
        keychain.locked = false
        try await sync(b)
        XCTAssertEqual(try b.read().state.selection(grant), sample)
        try await sync(b)
        try await sync(a)
        XCTAssertEqual(try a.read().state.grants.first?.phase, .delivered)
        // A third Mac must pair and accept independently. Its approval
        // invalidates any earlier replacement confirmation in the issuer UI.
        let c = vault()
        try await enroll(c, "login")
        try await sync(a)
        let third = try c.read().state.identity.id
        try a.edit { try $0.initiate(third, now: time) }
        try await sync(a)
        try await sync(c)
        let thirdPeer = try XCTUnwrap(c.read().state.pairs.first).id
        let thirdCode = try c.edit {
            try $0.answer(thirdPeer, now: time)
            return try $0.keys($0.link(thirdPeer), relay).id
        }
        XCTAssertNotEqual(code, thirdCode)
        try c.edit { try $0.confirm(thirdPeer, code: thirdCode, endpoint: relay, now: time) }
        try await sync(c)
        try await sync(a)
        try a.edit { try $0.confirm(thirdPeer, code: thirdCode, endpoint: relay, now: time) }
        try await sync(a)
        try a.edit { try $0.offer(source, to: thirdPeer, endpoint: relay, now: time) }
        try await sync(a)
        try await sync(c)
        let extra = try XCTUnwrap(c.read().state.grants.first).id
        try c.edit { try $0.accept(extra, endpoint: relay, now: time) }
        try await sync(c)
        try await sync(a)
        XCTAssertThrowsError(try a.edit {
            try $0.replace(source, value: replacement, approved: [grant], endpoint: relay, now: time)
        })
        try a.edit { try $0.replace(source, value: replacement, approved: [grant, extra], endpoint: relay, now: time) }
        try await sync(a)
        try await sync(b)
        XCTAssertEqual(try b.read().state.selection(grant), replacement)
        XCTAssertNil(try c.read().state.selection(extra))
        try await sync(b)
        try await sync(a)
        XCTAssertEqual(try a.read().state.grants.map(\.phase), [.delivered, .waiting])
        try await sync(c)
        XCTAssertEqual(try c.read().state.selection(extra), replacement)
        try await sync(c)
        try a.edit { try $0.send(grant, remove: true, endpoint: relay, now: time) }
        try await sync(a)
        try await sync(b)
        try await sync(b)
        try await sync(a)
        XCTAssertNil(try b.read().state.selection(grant))
        XCTAssertEqual(try a.read().state.grants.map(\.phase), [.removed, .delivered])
    }
}
