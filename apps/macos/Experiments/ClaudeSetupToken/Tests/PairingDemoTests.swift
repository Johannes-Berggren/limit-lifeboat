import Foundation
import XCTest
@testable import LifeboatPairingDemo

final class PairingDemoTests: XCTestCase {
    private let now = Date(timeIntervalSinceReferenceDate: 800_000_000)
    private let sender = DemoPair(.send)
    private let receiver = DemoPair(.receive)

    private func pair() throws {
        let sendCode = try sender.pin(receiver.publicKey)
        let receiveCode = try receiver.pin(sender.publicKey)
        XCTAssertEqual(sendCode, receiveCode)
        try sender.approve(code: receiveCode)
        try receiver.approve(code: sendCode)
    }

    func testRequiresTwoApprovalsAndRejectsRepinning() throws {
        XCTAssertThrowsError(try sender.pin(sender.publicKey))
        XCTAssertThrowsError(try sender.pin(Data()))
        XCTAssertThrowsError(try sender.approve(code: ""))
        let sendCode = try sender.pin(receiver.publicKey)
        let receiveCode = try receiver.pin(sender.publicKey)
        XCTAssertThrowsError(try sender.approve(code: "wrong"))
        XCTAssertThrowsError(try sender.issue())
        try sender.approve(code: receiveCode)
        let (packet, receipt) = try sender.issue()
        XCTAssertThrowsError(try receiver.receive(packet))
        XCTAssertThrowsError(try receiver.pin(DemoPair(.send).publicKey))
        try receiver.approve(code: sendCode)
        XCTAssertEqual(try receiver.receive(packet), receipt)
        XCTAssertThrowsError(try receiver.issue())
        XCTAssertThrowsError(try sender.receive(packet))
    }

    func testReplacementAfterLostDeliveryRejectsReplayAndOutOfOrderPackets() throws {
        try pair()
        let (first, firstReceipt) = try sender.issue()
        let (missed, _) = try sender.issue()
        let (replacement, receipt) = try sender.issue()
        XCTAssertEqual(try receiver.receive(first), firstReceipt)
        XCTAssertEqual(try receiver.receive(replacement), receipt)
        XCTAssertThrowsError(try receiver.receive(replacement))
        XCTAssertThrowsError(try receiver.receive(missed))
        XCTAssertThrowsError(try receiver.receive(first))
        XCTAssertEqual(receiver.activeReceipt(), receipt)
    }

    func testCorruptAndUntrustedUpdatesPreserveCurrentValue() throws {
        try pair()
        let (first, receipt) = try sender.issue()
        try receiver.receive(first)
        let (next, expected) = try sender.issue()

        var bytes = next.ciphertext
        bytes[bytes.startIndex] ^= 1
        XCTAssertThrowsError(try receiver.receive(.init(encapsulatedKey: next.encapsulatedKey, ciphertext: bytes)))
        XCTAssertThrowsError(try receiver.receive(.init(encapsulatedKey: first.encapsulatedKey, ciphertext: next.ciphertext)))
        XCTAssertThrowsError(try receiver.receive(.init(encapsulatedKey: Data(), ciphertext: bytes)))

        let stranger = DemoPair(.send)
        try stranger.approve(code: stranger.pin(receiver.publicKey))
        XCTAssertThrowsError(try receiver.receive(stranger.issue(removing: true).0))
        XCTAssertEqual(receiver.activeReceipt(), receipt)
        XCTAssertEqual(try receiver.receive(next), expected)
    }

    func testDifferentRecipientCannotOpenPacketEvenWithSenderKey() throws {
        try pair()
        let other = DemoPair(.receive)
        try other.approve(code: other.pin(sender.publicKey))
        XCTAssertThrowsError(try other.receive(sender.issue().0))
        XCTAssertNil(other.activeReceipt())
    }

    func testExpiredOrFutureDeliveryDoesNotAdvanceRevision() throws {
        try pair()
        let (valid, receipt) = try sender.issue(now: now)
        let (expired, _) = try sender.issue(now: now.addingTimeInterval(-600))
        let (future, _) = try sender.issue(now: now.addingTimeInterval(61))
        XCTAssertThrowsError(try receiver.receive(expired, now: now))
        XCTAssertThrowsError(try receiver.receive(future, now: now))
        XCTAssertEqual(try receiver.receive(valid, now: now), receipt)
        XCTAssertEqual(receiver.activeReceipt(now: now.addingTimeInterval(599)), receipt)
        XCTAssertNil(receiver.activeReceipt(now: now.addingTimeInterval(600)))
    }

    func testDelayedRemovalClosesBothEndsAndCannotBeUndoneByReplay() throws {
        try pair()
        let (first, _) = try sender.issue(now: now)
        try receiver.receive(first, now: now)
        let (removal, _) = try sender.issue(removing: true, now: now)
        XCTAssertThrowsError(try sender.issue())
        XCTAssertEqual(try receiver.receive(removal, now: now.addingTimeInterval(3600)), "removed")
        XCTAssertNil(receiver.activeReceipt(now: now))
        XCTAssertThrowsError(try receiver.receive(first, now: now))
        XCTAssertThrowsError(try receiver.receive(removal, now: now))
    }
}
