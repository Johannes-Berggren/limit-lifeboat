import CryptoKit
import Foundation

package enum SharingError: String, LocalizedError {
    case invalid = "Check the code, device and name. No change was made."
    case expired = "This code expired. Request a new one."
    case stale = "This update is out of date or belongs to another Mac."
    case locked = "Keychain is unavailable. Unlock this Mac and check the app’s signing profile."
    case full = "This preview vault is full. Remove an unused item first."
    case changed = "The vault changed. Reopen it and try again."
    case refused = "Claude rejected this token. Replace it before running again."
    case unavailable = "Claude Code could not complete this prompt. Check the signed executable and account selection."
    package var errorDescription: String? { rawValue }
}

/// Invitations exist only while the pairing sheet is open. Each pairing uses
/// distinct keys, even when the same two installations are paired again.
package final class PairingRequest {
    private let key = Curve25519.KeyAgreement.PrivateKey()
    private let issued: Date
    private let synthetic: Bool
    private var candidate: TrustedPair?
    private var confirmed = false
    private var peerIssued: Date?
    private var used = false
    package let invitation: String

    package init(synthetic: Bool, now: Date = Date()) {
        self.synthetic = synthetic
        issued = now
        let mode = synthetic ? "sample" : "private"
        invitation = "LL1.\(mode).\(Int(now.timeIntervalSince1970)).\(key.publicKey.rawRepresentation.base64EncodedString())"
    }

    package func compare(_ other: String, now: Date = Date()) throws -> String {
        guard !used, candidate == nil, other.utf8.count < 120 else { throw SharingError.invalid }
        let parts = other.components(separatedBy: ".")
        guard parts.count == 4, parts[0] == "LL1", parts[1] == (synthetic ? "sample" : "private"),
              let stamp = Int(parts[2]), String(stamp) == parts[2],
              let peer = Data(base64Encoded: parts[3]), peer.count == 32, peer.base64EncodedString() == parts[3],
              peer != key.publicKey.rawRepresentation else { throw SharingError.invalid }
        let date = Date(timeIntervalSince1970: TimeInterval(stamp))
        try checkTime(date, now: now)
        try checkTime(issued, now: now)
        let transcript = [invitation, other].sorted().joined(separator: "|")
        let pair = TrustedPair(secret: key.rawRepresentation, peer: peer, context: Data(SHA256.hash(data: Data(transcript.utf8))))
        peerIssued = date
        candidate = pair
        return pair.id
    }

    /// The owner must confirm the complete comparison on their own screen.
    package func confirm(_ code: String, now: Date = Date()) throws -> String {
        guard let pair = candidate, code == pair.id else { throw SharingError.invalid }
        try checkTime(issued, now: now)
        let proof = try pair.seal(Data("confirmed".utf8), purpose: "confirm")
        confirmed = true
        return proof
    }

    fileprivate func checkTime(_ date: Date, now: Date) throws {
        guard (-60..<600).contains(now.timeIntervalSince(date)) else { throw SharingError.expired }
    }

    func consume() {
        used = true
        candidate = nil
    }

    func finish(_ proof: String, synthetic: Bool, now: Date) throws -> TrustedPair {
        guard confirmed, synthetic == self.synthetic, let pair = candidate, let peerIssued else { throw SharingError.invalid }
        try checkTime(issued, now: now)
        try checkTime(peerIssued, now: now)
        guard try pair.open(proof, purpose: "confirm") == Data("confirmed".utf8) else { throw SharingError.invalid }
        return pair
    }
}

struct TrustedPair: Codable {
    let secret: Data
    let peer: Data
    let context: Data
    var name = ""

    var id: String {
        stride(from: 0, to: 12, by: 2).map { index in
            context[index..<(index + 2)].map { String(format: "%02X", $0) }.joined()
        }.joined(separator: "-")
    }

    private let suite = HPKE.Ciphersuite.Curve25519_SHA256_ChachaPoly
    private enum CodingKeys: CodingKey { case secret, peer, context, name }

    private func info(_ purpose: String, sender: Data) -> Data {
        Data("Lifeboat/paired/v1/\(purpose)".utf8) + context + sender
    }

    func seal(_ data: Data, purpose: String) throws -> String {
        let key = try Curve25519.KeyAgreement.PrivateKey(rawRepresentation: secret)
        var sender = try HPKE.Sender(
            recipientKey: Curve25519.KeyAgreement.PublicKey(rawRepresentation: peer), ciphersuite: suite,
            info: info(purpose, sender: key.publicKey.rawRepresentation), authenticatedBy: key
        )
        return try (sender.encapsulatedKey + sender.seal(data)).base64EncodedString()
    }

    func open(_ code: String, purpose: String) throws -> Data {
        guard code.utf8.count <= 12_000, let bytes = Data(base64Encoded: code), bytes.count > 48,
              bytes.base64EncodedString() == code else { throw SharingError.invalid }
        var recipient = try HPKE.Recipient(
            privateKey: Curve25519.KeyAgreement.PrivateKey(rawRepresentation: secret),
            ciphersuite: suite, info: info(purpose, sender: peer),
            encapsulatedKey: Data(bytes.prefix(32)),
            authenticatedBy: Curve25519.KeyAgreement.PublicKey(rawRepresentation: peer)
        )
        return try recipient.open(Data(bytes.dropFirst(32)))
    }
}
