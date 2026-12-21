import Foundation
import XCTest
@testable import LimitLifeboatSharing

private final class TestVaultStorage: VaultStorage {
    var item: (data: Data, revision: Data)?
    var writable = true
    func read() throws -> (data: Data, revision: Data)? { item }
    func commit(_ data: Data, replacing revision: Data?) throws {
        guard writable, revision == item?.revision else { throw SharingError.changed }
        guard data.count <= 3900 else { throw SharingError.full }
        item = (data, Data(UUID().uuidString.utf8))
    }
}

final class TrustedMacsTests: XCTestCase {
    private let studio = TestVaultStorage()
    private let air = TestVaultStorage()
    private var sender: SharingVault { SharingVault(store: studio, synthetic: true) }
    private var receiver: SharingVault { SharingVault(store: air, synthetic: true) }
    private let first = SyntheticToken.personal.value
    private let second = SyntheticToken.team.value
    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    @discardableResult
    private func pair(_ a: SharingVault, _ b: SharingVault, name: String = "Laptop") throws -> String {
        let left = PairingRequest(synthetic: a.synthetic, now: now)
        let right = PairingRequest(synthetic: b.synthetic, now: now)
        let code = try left.compare(right.invitation, now: now)
        XCTAssertEqual(try right.compare(left.invitation, now: now), code)
        let reply = try right.confirm(code, now: now)
        XCTAssertThrowsError(try a.pair(left, proof: reply, name: name, now: now))
        XCTAssertThrowsError(try left.confirm("wrong", now: now))
        let proof = try left.confirm(code, now: now)
        XCTAssertThrowsError(try a.pair(left, proof: proof, name: name, now: now))
        try a.pair(left, proof: reply, name: name, now: now)
        try b.pair(right, proof: proof, name: "Desktop", now: now)
        XCTAssertThrowsError(try a.pair(left, proof: reply, name: "Other", now: now))
        return code
    }

    private func offer() throws -> (source: UUID, grant: UUID) {
        let peer = try pair(sender, receiver)
        let source = try sender.save(name: "Work", token: first)
        let packet = try sender.offer(source: source, to: peer, now: now)
        let grant = try XCTUnwrap(sender.summary().outgoing.first?.id)
        XCTAssertThrowsError(try sender.send(grant))
        XCTAssertFalse(packet.contains(first))
        XCTAssertTrue(try receiver.preview(packet, now: now).contains("Work"))
        XCTAssertTrue(try receiver.summary().accounts.isEmpty)
        let reply = try XCTUnwrap(receiver.receive(packet, now: now))
        XCTAssertTrue(try receiver.summary().accounts.isEmpty)
        XCTAssertNil(try sender.receive(reply, now: now))
        XCTAssertThrowsError(try sender.receive(reply, now: now))
        XCTAssertThrowsError(try sender.deleteLocal(source))
        return (source, grant)
    }

    func testPairingIsMutualEphemeralAndSeparatedByMode() throws {
        let a = PairingRequest(synthetic: true, now: now)
        let b = PairingRequest(synthetic: false, now: now)
        let c = PairingRequest(synthetic: true, now: now)
        XCTAssertThrowsError(try a.compare(a.invitation, now: now))
        XCTAssertThrowsError(try a.compare(b.invitation, now: now))
        XCTAssertThrowsError(try a.compare(c.invitation, now: now.addingTimeInterval(600)))
        let code = try a.compare(c.invitation, now: now)
        XCTAssertThrowsError(try a.confirm(code, now: now.addingTimeInterval(600)))
        try pair(sender, receiver)
        XCTAssertEqual(try sender.summary().devices.count, 1)
        XCTAssertEqual(try receiver.summary().devices.count, 1)
        XCTAssertTrue(try receiver.summary().accounts.isEmpty)
    }

    func testTokenBoundaryAndLabelValidation() throws {
        let realMode = SharingVault(store: TestVaultStorage(), synthetic: false)
        XCTAssertThrowsError(try realMode.save(name: "Work", token: first))
        let unknownSample = first + "-unknown"
        let refresh = first.replacingOccurrences(of: "oat01-", with: "ort01-")
        for vault in [realMode, sender] {
            XCTAssertThrowsError(try vault.save(name: "Work", token: unknownSample))
            XCTAssertThrowsError(try vault.save(name: "Work", token: refresh))
        }
        XCTAssertThrowsError(try sender.save(name: first, token: second))
        XCTAssertThrowsError(try sender.save(name: "Work\n", token: second))
        let id = try sender.save(name: "Work", token: first)
        XCTAssertThrowsError(try sender.save(name: "work", token: second))
        XCTAssertThrowsError(try sender.save(name: "Home", token: second, replacing: id))
        XCTAssertEqual(try sender.selected(id), first)
        XCTAssertThrowsError(try sender.run(id, binary: "/bin/sh", prompt: "never"))
        XCTAssertThrowsError(try SharingVault(namespace: "example", group: nil, synthetic: false).summary())
    }

    func testEarlierInvitationExpiresDuringConfirmation() throws {
        let old = PairingRequest(synthetic: true, now: now.addingTimeInterval(-590))
        let fresh = PairingRequest(synthetic: true, now: now)
        let code = try fresh.compare(old.invitation, now: now)
        XCTAssertEqual(try old.compare(fresh.invitation, now: now), code)
        let proof = try old.confirm(code, now: now)
        _ = try fresh.confirm(code, now: now)
        XCTAssertThrowsError(try sender.pair(fresh, proof: proof, name: "Old", now: now.addingTimeInterval(11)))
        XCTAssertTrue(try sender.summary().devices.isEmpty)
    }

    func testUnavailableSignatureAndFullStorageFailClosed() throws {
        let blocked = SharingVault(store: studio, synthetic: true) { throw SharingError.locked }
        XCTAssertThrowsError(try blocked.save(name: "Blocked", token: first))
        XCTAssertNil(studio.item)
        let preview = SharingVault(store: studio, synthetic: false)
        let example = "sk-ant-oat01-in-memory-test"
        let id = try preview.save(name: "Stored", token: example)
        XCTAssertThrowsError(try preview.save(name: "Stored", token: example + String(repeating: "a", count: 3900),
                                              replacing: id))
        XCTAssertEqual(try preview.selected(id), example)
        XCTAssertThrowsError(try sender.summary())
        studio.item = (Data("bad".utf8), Data())
        XCTAssertThrowsError(try preview.save(name: "Different", token: example))
        XCTAssertEqual(studio.item?.data, Data("bad".utf8))
    }

    func testKeychainFailureCannotAcknowledgeOrDestroyLastGoodValue() throws {
        let (_, id) = try offer()
        let message = try sender.send(id, now: now)
        air.writable = false
        XCTAssertThrowsError(try receiver.receive(message, now: now))
        XCTAssertTrue(try receiver.summary().accounts.isEmpty)
        XCTAssertEqual(try sender.summary().outgoing.first?.phase, .sent)
        air.writable = true
        let reply = try XCTUnwrap(receiver.receive(message, now: now))
        XCTAssertNil(try sender.receive(reply, now: now))
        XCTAssertEqual(try sender.summary().outgoing.first?.phase, .delivered)
        XCTAssertEqual(try receiver.selected(id), first)
        air.writable = false
        let removal = try sender.send(id, removing: true, now: now)
        XCTAssertThrowsError(try receiver.receive(removal, now: now))
        XCTAssertEqual(try receiver.selected(id), first)
        XCTAssertEqual(try sender.summary().outgoing.first?.phase, .removing)
    }

    func testReplacementOutOfOrderReplayAndTerminalRemoval() throws {
        let (source, id) = try offer()
        let old = try sender.send(id, now: now)
        let firstReceipt = try XCTUnwrap(receiver.receive(old, now: now))
        try sender.save(name: "Work", token: second, replacing: source)
        XCTAssertThrowsError(try sender.receive(firstReceipt, now: now))
        _ = try sender.send(id, now: now)
        let update = try sender.send(id, now: now)
        let damaged = String(update.dropLast(4)) + "AAAA"
        XCTAssertThrowsError(try receiver.receive(damaged, now: now))
        XCTAssertThrowsError(try receiver.receive(update, now: now.addingTimeInterval(601)))
        XCTAssertEqual(try receiver.selected(id), first)
        let reply = try XCTUnwrap(receiver.receive(update, now: now))
        XCTAssertThrowsError(try receiver.receive(update, now: now))
        XCTAssertThrowsError(try receiver.receive(old, now: now))
        XCTAssertEqual(try receiver.selected(id), second)
        let removal = try sender.send(id, removing: true, now: now)
        XCTAssertThrowsError(try sender.receive(reply, now: now))
        XCTAssertThrowsError(try sender.send(id, now: now))
        let removed = try XCTUnwrap(receiver.receive(removal, now: now.addingTimeInterval(800)))
        XCTAssertNil(try sender.receive(removed, now: now.addingTimeInterval(801)))
        XCTAssertThrowsError(try receiver.receive(update, now: now))
        XCTAssertThrowsError(try receiver.selected(id))
        XCTAssertTrue(try receiver.summary().accounts.isEmpty)
        try sender.deleteLocal(source)
        XCTAssertTrue(try sender.summary().accounts.isEmpty)
    }

    func testMultipleRecipientsAndForgettingOneDevice() throws {
        let (source, id) = try offer()
        let third = SharingVault(store: TestVaultStorage(), synthetic: true)
        let peer = try pair(sender, third, name: "Additional laptop")
        let packet = try sender.send(id, now: now)
        XCTAssertThrowsError(try third.receive(packet, now: now))
        _ = try receiver.receive(packet, now: now)
        XCTAssertThrowsError(try receiver.offer(source: id, to: XCTUnwrap(receiver.summary().devices.first?.id)))
        let extra = try sender.offer(source: source, to: peer, now: now)
        XCTAssertThrowsError(try receiver.receive(extra, now: now))
        let proof = try XCTUnwrap(third.receive(extra, now: now))
        _ = try sender.receive(proof, now: now)
        XCTAssertEqual(try sender.summary().outgoing.count, 2)
        let firstPeer = try XCTUnwrap(receiver.summary().devices.first?.id)
        try receiver.forget(firstPeer)
        XCTAssertThrowsError(try receiver.selected(id))
        XCTAssertThrowsError(try receiver.receive(packet, now: now))
        try sender.forget(firstPeer)
        XCTAssertEqual(try sender.summary().outgoing.map(\.peer), [peer])
        XCTAssertEqual(try sender.selected(source), first)
    }
}
