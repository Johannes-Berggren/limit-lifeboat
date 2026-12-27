import Darwin
import Foundation
import LimitLifeboatCore

/// Pi owns sign-in and renewal. The app only ever snapshots its openai-codex
/// entry, under a separate Keychain service. Never import Codex CLI tokens.
struct PiLoginStore {
    enum Failure: LocalizedError {
        case unavailable, unsupported, unmatched, busy, notLinked, changed, vault

        var errorDescription: String? {
            switch self {
            case .unavailable: return "Sign in with pi auth login openai-codex, then save the Pi login."
            case .unsupported: return "Check the default Pi login file and its permissions."
            case .unmatched: return "Pi needs a single saved Codex account with the same workspace and email."
            case .busy: return "Pi is updating its login. Try again once it finishes."
            case .notLinked: return "Save both Pi logins in Limit Lifeboat before switching."
            case .changed: return "The Pi login changed. Check the current account and try again."
            case .vault: return "Could not access the saved Pi login. Check Keychain and save the login again."
            }
        }
    }

    private static let maxSize = 4_194_304
    private static let provider = "openai-codex"
    private static let relativePath = ".pi/agent/auth.json"
    let home: URL
    private let file: URL
    private let vault: CredentialStoreProtocol
    private let validate: () throws -> Void

    init(home: URL, vault: CredentialStoreProtocol, validate: @escaping () throws -> Void) {
        self.home = home
        self.file = home.resolvingSymlinksInPath().appendingPathComponent(Self.relativePath)
        self.vault = vault
        self.validate = validate
    }

    private struct Login {
        let accountId: String
        let email: String
        let data: Data

        init(_ object: [String: Any]) throws {
            // Check both the workspace and the member. This is a routing hint,
            // not authentication. Only Pi authenticates with OpenAI.
            guard object["type"] as? String == "oauth",
                  let id = object["accountId"] as? String, !id.isEmpty,
                  let access = object["access"] as? String,
                  let refresh = object["refresh"] as? String, !refresh.isEmpty,
                  let expires = object["expires"] as? Double, expires > 0,
                  let claims = CodexIdentityReader.decodeJWTPayload(access),
                  let auth = claims["https://api.openai.com/auth"] as? [String: Any],
                  auth["chatgpt_account_id"] as? String == id,
                  let email = (claims["https://api.openai.com/profile"] as? [String: Any])?["email"] as? String
                    ?? claims["email"] as? String, !email.isEmpty else { throw Failure.unsupported }
            self.accountId = id
            self.email = email.lowercased()
            data = try JSONSerialization.data(withJSONObject: object, options: .sortedKeys)
        }

        func match(_ profiles: [AccountProfile]) throws -> UUID {
            let matches = profiles.filter {
                $0.provider == .codex && $0.identity?.accountID == accountId &&
                    $0.identity?.email?.lowercased() == email
            }
            guard matches.count == 1, let id = matches.first?.id else { throw Failure.unmatched }
            return id
        }
    }

    func inspect(profiles: [AccountProfile], linked: Set<UUID>, save: Bool) throws -> UUID {
        try withLogin { _, login, _ in
            let id = try login.match(profiles)
            if save || linked.contains(id) {
                try capture(login, for: id, allowInsert: save)
            }
            return id
        }
    }

    func forget(_ id: UUID) throws {
        try validate()
        try vault.deleteSnapshot(for: id, accessMode: .nonInteractive)
    }

    /// Returns the previous account. A logout or an unlinked external sign-in
    /// is never an invitation to restore a session from Keychain.
    func activate(_ target: UUID, profiles: [AccountProfile], linked: Set<UUID>) throws -> UUID {
        guard linked.contains(target) else { throw Failure.notLinked }
        return try withLogin { document, login, original in
            let current = try login.match(profiles)
            guard linked.contains(current) else { throw Failure.notLinked }
            try capture(login, for: current, allowInsert: false)
            guard current != target else { return current }
            guard let saved = try vault.loadSnapshot(for: target, accessMode: .nonInteractive),
                  saved.provider == .codex, saved.items.count == 1,
                  let item = saved.items.first, item.relativePath == Self.relativePath,
                  item.kind == .jsonFields, item.ownedJSONKeys == [Self.provider],
                  let entry = try JSONSerialization.jsonObject(with: item.contents) as? [String: Any],
                  try Login(entry).match(profiles) == target else { throw Failure.vault }
            var updated = document
            updated[Self.provider] = entry
            let data = try JSONSerialization.data(withJSONObject: updated, options: [.prettyPrinted, .sortedKeys])
            guard data.count <= Self.maxSize else { throw Failure.unsupported }
            try replace(original: original, with: data)
            return current
        }
    }

    private func capture(_ login: Login, for id: UUID, allowInsert: Bool) throws {
        let snapshot = CredentialSnapshot(provider: .codex, items: [
            CredentialSnapshotItem(relativePath: Self.relativePath, kind: .jsonFields,
                                   contents: login.data, posixPermissions: 0o600, ownedJSONKeys: [Self.provider])
        ])
        if let old = try vault.loadVersionedSnapshot(for: id, accessMode: .nonInteractive) {
            guard old.snapshot.items != snapshot.items else { return }
            guard let revision = old.revision,
                  try vault.replaceSnapshot(snapshot, for: id, ifRevisionMatches: revision,
                                            accessMode: .nonInteractive) != nil else { throw Failure.changed }
        } else {
            guard allowInsert, try vault.insertSnapshotIfAbsent(snapshot, for: id, accessMode: .nonInteractive)
            else { throw Failure.vault }
        }
    }

    private func withLogin<T>(_ body: ([String: Any], Login, Data) throws -> T) throws -> T {
        try validate()
        let agent = file.deletingLastPathComponent()
        for directory in [agent.deletingLastPathComponent(), agent] {
            var info = stat()
            guard lstat(directory.path, &info) == 0 else { throw Failure.unavailable }
            guard info.st_mode & S_IFMT == S_IFDIR, info.st_uid == geteuid(),
                  info.st_mode & 0o022 == 0 else { throw Failure.unsupported }
        }
        // Same exclusive directory as Pi's proper-lockfile. Never break another
        // writer's lock. Do not open any interactive Keychain UI while held.
        let lock = file.appendingPathExtension("lock")
        guard mkdir(lock.path, 0o700) == 0 else { throw Failure.busy }
        defer { rmdir(lock.path) }
        let original = try read()
        guard let document = try? JSONSerialization.jsonObject(with: original) as? [String: Any] else {
            throw Failure.unsupported
        }
        guard let entry = document[Self.provider] as? [String: Any] else { throw Failure.unavailable }
        return try body(document, Login(entry), original)
    }

    private func read() throws -> Data {
        let fd = open(file.path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        guard fd >= 0 else { throw Failure.unavailable }
        let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        defer { try? handle.close() }
        var info = stat()
        guard fstat(fd, &info) == 0, info.st_mode & S_IFMT == S_IFREG,
              info.st_uid == geteuid(), info.st_nlink == 1, info.st_mode & 0o077 == 0,
              info.st_size > 0, info.st_size <= Self.maxSize,
              let bytes = try handle.read(upToCount: Int(info.st_size)),
              bytes.count == info.st_size else { throw Failure.unsupported }
        return bytes
    }

    private func replace(original: Data, with data: Data) throws {
        let staged = file.deletingLastPathComponent().appendingPathComponent(".lifeboat-\(UUID().uuidString)")
        let fd = open(staged.path, O_WRONLY | O_CREAT | O_EXCL | O_CLOEXEC, 0o600)
        guard fd >= 0 else { throw Failure.unsupported }
        defer { unlink(staged.path) }
        let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        try handle.write(contentsOf: data)
        try handle.synchronize()
        try handle.close()
        try validate()
        guard try read() == original else { throw Failure.changed }
        guard rename(staged.path, file.path) == 0 else { throw Failure.unsupported }
    }
}
