import CryptoKit
import Foundation

/// One temporary, one-way pairing. The only payloads the sender can create
/// are fresh random fixtures and a removal. Never load an actual credential.
final class DemoPair {
    enum Role: String { case send, receive }
    enum Failure: Error { case invalidPeer, notApproved, closed, wrongRole, invalidMessage, stale, expired }

    struct Envelope: Codable {
        let encapsulatedKey: Data
        let ciphertext: Data
    }

    private struct Update: Codable {
        let revision: UInt64
        let issuedAt: Date
        let fixture: Data? // nil permanently closes this pairing

        var receipt: String {
            guard let fixture else { return "removed" }
            // Only compare random 256-bit fixtures. Never log a real token's digest.
            return "revision \(revision) \(DemoPair.fingerprint(fixture))"
        }
    }

    private let suite = HPKE.Ciphersuite.Curve25519_SHA256_ChachaPoly
    private let key = Curve25519.KeyAgreement.PrivateKey()
    private let role: Role
    private var peer: Curve25519.KeyAgreement.PublicKey?
    private var context = Data("LimitLifeboat/synthetic-pair/v1".utf8)
    private var approved = false
    private var latest: Update?

    init(_ role: Role) { self.role = role }

    var publicKey: Data { key.publicKey.rawRepresentation }

    /// Each role contributes one fixed-size public key in sender-first order.
    /// Both operators must compare the resulting code over a trusted channel.
    func pin(_ bytes: Data) throws -> String {
        guard peer == nil, bytes.count == 32, bytes != publicKey else { throw Failure.invalidPeer }
        peer = try Curve25519.KeyAgreement.PublicKey(rawRepresentation: bytes)
        context.append(role == .send ? publicKey : bytes)
        context.append(role == .send ? bytes : publicKey)
        return Self.fingerprint(context)
    }

    func approve(code: String) throws {
        guard peer != nil, code == Self.fingerprint(context) else { throw Failure.notApproved }
        approved = true
    }

    private static func fingerprint(_ data: Data) -> String {
        SHA256.hash(data: data).prefix(12).map { String(format: "%02x", $0) }.joined()
    }

    private func approvedPeer(for requiredRole: Role) throws -> Curve25519.KeyAgreement.PublicKey {
        guard role == requiredRole else { throw Failure.wrongRole }
        guard approved, let peer else { throw Failure.notApproved }
        if let latest, latest.fixture == nil { throw Failure.closed }
        return peer
    }

    /// Each revision uses an independent HPKE context so an offline recipient
    /// can skip a lost delivery without getting stuck on a missing message.
    func issue(removing: Bool = false, now: Date = Date()) throws -> (Envelope, String) {
        let recipient = try approvedPeer(for: .send)
        let update = Update(
            revision: (latest?.revision ?? 0) + 1,
            issuedAt: now,
            fixture: removing ? nil : SymmetricKey(size: .bits256).withUnsafeBytes { Data($0) }
        )
        var sender = try HPKE.Sender(
            recipientKey: recipient, ciphersuite: suite, info: context, authenticatedBy: key
        )
        let envelope = Envelope(
            encapsulatedKey: sender.encapsulatedKey,
            ciphertext: try sender.seal(JSONEncoder().encode(update))
        )
        latest = update
        return (envelope, update.receipt)
    }

    @discardableResult
    func receive(_ envelope: Envelope, now: Date = Date()) throws -> String {
        let sender = try approvedPeer(for: .receive)
        guard envelope.encapsulatedKey.count == 32, envelope.ciphertext.count <= 1024 else {
            throw Failure.invalidMessage
        }
        var recipient = try HPKE.Recipient(
            privateKey: key, ciphersuite: suite, info: context,
            encapsulatedKey: envelope.encapsulatedKey, authenticatedBy: sender
        )
        let plaintext = try recipient.open(envelope.ciphertext)
        let update = try JSONDecoder().decode(Update.self, from: plaintext)
        guard update.revision > (latest?.revision ?? 0) else { throw Failure.stale }
        if let fixture = update.fixture {
            guard fixture.count == 32 else { throw Failure.invalidMessage }
            guard Self.fresh(update, now: now) else { throw Failure.expired }
        }
        // A delayed removal still takes effect. A malformed or unverified
        // packet must never advance the high-water mark or replace a fixture.
        latest = update
        return update.receipt
    }

    func activeReceipt(now: Date = Date()) -> String? {
        guard let latest, latest.fixture != nil, Self.fresh(latest, now: now) else { return nil }
        return latest.receipt
    }

    private static func fresh(_ update: Update, now: Date) -> Bool {
        let age = now.timeIntervalSince(update.issuedAt)
        return age >= -60 && age < 600
    }
}

@main
enum PairingDemo {
    static func main() {
        guard CommandLine.arguments.count == 2,
              let role = DemoPair.Role(rawValue: CommandLine.arguments[1]) else {
            print("Usage: LifeboatPairingDemo send|receive")
            exit(1)
        }
        let pair = DemoPair(role)
        do {
            output("Public key \(pair.publicKey.base64EncodedString())")
            output("Paste the other device's public key.")
            guard let line = readLine(), line.utf8.count == 44, let key = Data(base64Encoded: line) else {
                throw DemoPair.Failure.invalidPeer
            }
            output("Compare \(try pair.pin(key))")
            output("Verify both codes match, then enter the code from the other device.")
            try pair.approve(code: readLine() ?? "")
        } catch {
            output("Pairing cancelled.")
            exit(1)
        }

        output(role == .send ? "Ready. Enter issue, remove or quit." : "Ready. Paste a packet, or enter status or quit.")
        while let line = readLine(), line != "quit" {
            do {
                switch role {
                case .send:
                    guard line == "issue" || line == "remove" else { throw DemoPair.Failure.invalidMessage }
                    let (packet, receipt) = try pair.issue(removing: line == "remove")
                    output("Packet \(try JSONEncoder().encode(packet).base64EncodedString())")
                    output("Expected \(receipt)")
                case .receive:
                    if line == "status" {
                        output("Active \(pair.activeReceipt() ?? "none")")
                        continue
                    }
                    guard line.utf8.count <= 2048, let data = Data(base64Encoded: line) else {
                        throw DemoPair.Failure.invalidMessage
                    }
                    let packet = try JSONDecoder().decode(DemoPair.Envelope.self, from: data)
                    output("Accepted \(try pair.receive(packet))")
                }
            } catch {
                output("Rejected")
            }
        }
    }

    private static func output(_ message: String) {
        print(message)
        fflush(stdout)
    }
}
