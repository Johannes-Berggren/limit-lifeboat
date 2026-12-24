import CryptoKit
import Foundation

enum RelayFailure: Error {
    case signedOut, expired, refused, offline, backoff
}

struct DeviceIdentity: Codable {
    private(set) var id = UUID()
    private(set) var secret = Curve25519.Signing.PrivateKey().rawRepresentation
    var account: UUID?
    var active = false
    enum CodingKeys: CodingKey { case id, secret, account, active }
}

struct Envelope: Codable, Equatable {
    enum Kind: String, Codable { case hello, reply, proof, data }
    let id: UUID
    let from: UUID
    let to: UUID
    let pair: UUID
    let kind: Kind
    let created: Int
    var body: String

    var purpose: String { "LL2/\(pair)/\(from)/\(to)/\(kind.rawValue)/\(created)/\(id)" }
}

struct Exchange: Codable {
    var put: [Envelope] = []
    var ack: [UUID] = []
    var cancel: [UUID] = []
    var cursor = 0
}

struct Reply: Decodable {
    var flow: UUID?
    var pending: Bool?
    var account: UUID?
    var devices: [UUID]?
    var messages: [Envelope]?
    var cursor: Int?
    var signedOut: Bool?
}

struct RelayEndpoint {
    let origin: String
    let synthetic: Bool

    init(origin: String, synthetic: Bool) throws {
        guard let url = URLComponents(string: origin), let host = url.host, !host.isEmpty,
              url.port.map({ (1...65535).contains($0) }) ?? true,
              host.wholeMatch(of: #/[a-z0-9.-]+/#) != nil,
              (url.scheme == "https" || (synthetic && url.scheme == "http" && host == "localhost")),
              origin == "\(url.scheme ?? "")://\(host)" + (url.port.map { ":\($0)" } ?? ""),
              url.port != (url.scheme == "https" ? 443 : 80) else { throw SharingError.invalid }
        self.origin = origin
        self.synthetic = synthetic
    }

    var mode: String { synthetic ? "sample" : "private" }

    func request(_ op: String, identity: DeviceIdentity, flow: UUID? = nil,
                 exchange: Exchange = Exchange(), now: Int) throws -> URLRequest {
        struct Body: Encodable {
            let op, mode: String
            let device: UUID
            let publicKey: Data
            let account, flow: UUID?
            let timestamp: Int
            let nonce = UUID()
            let put: [Envelope]
            let ack, cancel: [UUID]
            let cursor: Int
        }
        guard let url = URL(string: origin + "/v2/device") else { throw SharingError.invalid }
        let key = try Curve25519.Signing.PrivateKey(rawRepresentation: identity.secret)
        let bytes = try JSONEncoder().encode(Body(op: op, mode: mode, device: identity.id,
            publicKey: key.publicKey.rawRepresentation, account: identity.account, flow: flow, timestamp: now,
            put: exchange.put, ack: exchange.ack, cancel: exchange.cancel, cursor: exchange.cursor))
        let proof = try key.signature(for: Data("Lifeboat/device/v2\n\(origin)\n".utf8) + bytes)
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 15)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue(proof.base64EncodedString(), forHTTPHeaderField: "X-Lifeboat-Signature")
        request.httpBody = bytes
        return request
    }
}

final class DeliveryTransport: NSObject, URLSessionTaskDelegate {
    private let session: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.urlCache = nil
        config.httpCookieStorage = nil
        config.urlCredentialStorage = nil
        config.timeoutIntervalForResource = 30
        return URLSession(configuration: config)
    }()

    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(nil)
    }

    func send(_ request: URLRequest) async throws -> Reply {
        let (bytes, response) = try await session.bytes(for: request, delegate: self)
        guard let http = response as? HTTPURLResponse else { throw RelayFailure.offline }
        switch http.statusCode {
        case 200: break
        case 401: throw RelayFailure.signedOut
        case 410: throw RelayFailure.expired
        case 429: throw RelayFailure.backoff
        case 400, 403, 409: throw RelayFailure.refused
        default: throw RelayFailure.offline
        }
        var body = Data()
        for try await byte in bytes {
            guard body.count < 500_000 else { throw RelayFailure.refused }
            body.append(byte)
        }
        return try JSONDecoder().decode(Reply.self, from: body)
    }
}
