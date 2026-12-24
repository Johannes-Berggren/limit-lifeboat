import CryptoKit
import Foundation

// Keep an immutable, authenticated snapshot on disk. Its one-use key and
// current file ID live together in one compare-and-swap Keychain item. A
// crash can leave an orphan ciphertext but cannot expose half a transaction.
struct DeliveryStore {
    private struct Root: Codable {
        let id: UUID
        let key: Data
    }

    let directory: URL
    let keychain: VaultStorage
    let validate: @Sendable () throws -> Void

    private func url(_ id: UUID) -> URL { directory.appendingPathComponent(id.uuidString + ".sealed") }

    func read() throws -> (state: DeliveryState, version: Data?, id: UUID?) {
        try validate()
        guard let item = try keychain.read() else { return (DeliveryState(), nil, nil) }
        let root = try JSONDecoder().decode(Root.self, from: item.data)
        let file = url(root.id)
        guard root.key.count == 32, let size = try file.resourceValues(forKeys: [.fileSizeKey]).fileSize,
              size <= 8_388_608 else { throw SharingError.locked }
        let box = try AES.GCM.SealedBox(combined: Data(contentsOf: file))
        let raw = try AES.GCM.open(box, using: SymmetricKey(data: root.key),
                                   authenticating: Data(root.id.uuidString.utf8))
        return (try JSONDecoder().decode(DeliveryState.self, from: raw), item.revision, root.id)
    }

    func edit<T>(_ body: (inout DeliveryState) throws -> T) throws -> T {
        var snapshot = try read()
        let result = try body(&snapshot.state)
        let key = SymmetricKey(size: .bits256)
        let root = Root(id: UUID(), key: key.withUnsafeBytes { Data($0) })
        let bytes = try JSONEncoder().encode(snapshot.state)
        guard bytes.count <= 8_300_000, let box = try AES.GCM.seal(bytes, using: key,
            authenticating: Data(root.id.uuidString.utf8)).combined else { throw SharingError.full }
        var folder = directory
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        var options = URLResourceValues()
        options.isExcludedFromBackup = true
        try folder.setResourceValues(options)
        let path = url(root.id)
        try box.write(to: path, options: .withoutOverwriting)
        do {
            let handle = try FileHandle(forWritingTo: path)
            try handle.synchronize()
            try handle.close()
            try validate()
            try keychain.commit(JSONEncoder().encode(root), replacing: snapshot.version)
        } catch {
            try? FileManager.default.removeItem(at: path)
            throw error
        }
        if let previous = snapshot.id { try? FileManager.default.removeItem(at: url(previous)) }
        return result
    }
}
