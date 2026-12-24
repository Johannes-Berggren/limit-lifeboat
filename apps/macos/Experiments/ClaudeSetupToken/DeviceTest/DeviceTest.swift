// Compile directly for login Keychain tests, or use protected_test.py for
// a signed, data protection Keychain build. Both use built-in samples only.
// This harness never selects the app's namespace or accepts a credential.
import Foundation
#if PROTECTED_DEVICE_TEST
import Security
#endif

@main
struct DeviceTest {
    static func main() {
        let args = CommandLine.arguments
        #if PROTECTED_DEVICE_TEST
        guard let group = protectedGroup() else {
            print("Protected test requires its own provisioned Keychain group.")
            exit(2)
        }
        if args.count == 2, args[1] == "--self-test" {
            let manual = selfTest(group: group)
            let automatic = deliveryTest(group: group)
            exit(manual && automatic ? 0 : 3)
        }
        if args.count == 3, args[1] == "--inspect-delivery", let id = UUID(uuidString: args[2]) {
            do {
                let state = try deliveryStore(group: group, id: id).read().state
                guard state.tokens.count == 1, state.tokens.first?.value == SyntheticToken.team.value,
                      state.queue.count == 1, state.queue.first?.envelope.kind == .hello else { exit(3) }
                exit(0)
            } catch { exit(3) }
        }
        #else
        let group: String? = nil
        #endif
        guard args.count == 2, let id = UUID(uuidString: args[1]) else { exit(1) }
        let keychain = SharingKeychain(namespace: "com.limitlifeboat.test." + id.uuidString, group: group, synthetic: true)
        let request = PairingRequest(synthetic: true)
        let vault = SharingVault(store: keychain, synthetic: true)
        print("Ready \(request.invitation)")
        fflush(stdout)
        while let line = readLine(), line != "quit" {
            let fields = line.split(separator: " ", maxSplits: 1).map(String.init)
            guard let command = fields.first else { continue }
            let input = fields.count == 2 ? fields[1] : ""
            do {
                let info = try vault.summary()
                let answer: String?
                switch command {
                case "compare": answer = try request.compare(input)
                case "confirm": answer = try request.confirm(input)
                case "finish":
                    try vault.pair(request, proof: input, name: "Test Mac")
                    answer = nil
                case "offer":
                    guard let device = info.devices.first else { throw SharingError.stale }
                    let account = try vault.save(name: "Travel", token: SyntheticToken.personal.value)
                    answer = try vault.offer(source: account, to: device.id)
                case "receive":
                    _ = try vault.preview(input)
                    answer = try vault.receive(input)
                case "replace":
                    guard let account = info.accounts.first else { throw SharingError.stale }
                    try vault.save(name: "Travel", token: SyntheticToken.team.value, replacing: account.id)
                    answer = nil
                case "send", "remove":
                    guard let access = info.outgoing.first else { throw SharingError.stale }
                    answer = try vault.send(access.id, removing: command == "remove")
                case "inspect":
                    guard let account = info.accounts.first else {
                        print("Result empty")
                        fflush(stdout)
                        continue
                    }
                    let selected = try vault.selected(account.id)
                    guard let match = SyntheticToken.allCases.first(where: { $0.value == selected }) else {
                        throw SharingError.invalid
                    }
                    answer = match.rawValue
                case "launch":
                    let options = input.split(separator: " ", maxSplits: 1)
                    guard options.count == 2, let port = UInt16(options[0]), let account = info.accounts.first else {
                        throw SharingError.invalid
                    }
                    let turn = try ClaudeTurn(binary: String(options[1]), mode: .fixture(port))
                    let result = try turn.run(token: vault.selected(account.id), prompt: "fixture")
                    guard SyntheticToken(rawValue: result) != nil else { throw SharingError.invalid }
                    answer = result
                case "clean":
                    try keychain.removeTestItem()
                    guard try keychain.read() == nil else { throw SharingError.locked }
                    answer = "clean"
                default: throw SharingError.invalid
                }
                print("Result \(answer ?? "ok")")
            } catch {
                print("Result rejected")
            }
            fflush(stdout)
        }
    }

    #if PROTECTED_DEVICE_TEST
    static func protectedGroup() -> String? {
        let bundle = "com.limitlifeboat.test.protected"
        guard Bundle.main.bundleIdentifier == bundle, let task = SecTaskCreateFromSelf(nil),
              let team = SecTaskCopyValueForEntitlement(task, "com.apple.developer.team-identifier" as CFString, nil) as? String,
              let groups = SecTaskCopyValueForEntitlement(task, "keychain-access-groups" as CFString, nil) as? [String],
              groups == [team + "." + bundle] else { return nil }
        return groups.first
    }

    static func deliveryStore(group: String, id: UUID) -> DeliveryStore {
        let keychain = SharingKeychain(namespace: "com.limitlifeboat.test." + id.uuidString,
                                       group: group, synthetic: true)
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("DeliveryTest-" + id.uuidString)
        return DeliveryStore(directory: folder, keychain: keychain, validate: {})
    }

    // Independent of the LL1 record. Exercise the real data protection
    // Keychain and restart the test process with a pending LL2 outbox.
    static func deliveryTest(group: String) -> Bool {
        let id = UUID()
        let store = deliveryStore(group: group, id: id)
        var success = false
        do {
            let endpoint = try RelayEndpoint(origin: "http://localhost:8787", synthetic: true)
            let source = try store.edit { state in
                try state.save(label: "Test", value: SyntheticToken.personal.value, endpoint: endpoint)
                guard let first = state.tokens.first else { throw SharingError.invalid }
                return first.id
            }
            try store.edit { state in
                let peer = UUID()
                state.devices = [peer]
                let now = Int(Date().timeIntervalSince1970)
                try state.initiate(peer, now: now)
                try state.replace(source, value: SyntheticToken.team.value, approved: [], endpoint: endpoint, now: now)
            }
            let child = Process()
            child.executableURL = Bundle.main.executableURL
            child.arguments = ["--inspect-delivery", id.uuidString]
            try child.run()
            child.waitUntilExit()
            success = child.terminationReason == .exit && child.terminationStatus == 0
        } catch SharingError.locked {
            print("Protected delivery Keychain unavailable. Automatic delivery stopped.")
        } catch {
            print("Could not update protected automatic delivery storage.")
        }
        do {
            guard let item = store.keychain as? SharingKeychain else { throw SharingError.invalid }
            try item.removeTestItem()
            guard try item.read() == nil else { throw SharingError.locked }
            if FileManager.default.fileExists(atPath: store.directory.path) {
                try FileManager.default.removeItem(at: store.directory)
            }
        } catch {
            print("Cleanup failed for automatic delivery test ID \(id).")
            return false
        }
        print(success ? "PASS protected delivery snapshot, outbox restart and cleanup." : "Delivery test failed.")
        return success
    }

    // Reopen through a fresh copy of this signed process. The only input to
    // that child is a disposable test ID and the literal "inspect" command.
    static func selfTest(group: String) -> Bool {
        let id = UUID().uuidString
        let store = SharingKeychain(namespace: "com.limitlifeboat.test." + id, group: group, synthetic: true)
        let vault = SharingVault(store: store, synthetic: true)
        var success = false
        do {
            guard try store.read() == nil else { return false }
            let source = try vault.save(name: "Test", token: SyntheticToken.personal.value)
            guard let first = try store.read() else { throw SharingError.locked }
            try vault.save(name: "Test", token: SyntheticToken.team.value, replacing: source)
            do {
                try store.commit(first.data, replacing: first.revision)
                throw SharingError.invalid
            } catch SharingError.changed {
                // A stale write must not replace the new value.
            }
            let child = Process()
            child.executableURL = Bundle.main.executableURL
            child.arguments = [id]
            let input = Pipe()
            let output = Pipe()
            child.standardInput = input
            child.standardOutput = output
            try child.run()
            try input.fileHandleForWriting.write(contentsOf: Data("inspect\nquit\n".utf8))
            try input.fileHandleForWriting.close()
            let result = output.fileHandleForReading.readDataToEndOfFile()
            child.waitUntilExit()
            success = child.terminationStatus == 0 && String(decoding: result, as: UTF8.self).hasSuffix("Result team\n")
        } catch {
            print("Protected read or write failed. Check the sign-in session, unlock state and profile.")
        }
        do {
            try store.removeTestItem()
            guard try store.read() == nil else { throw SharingError.locked }
        } catch {
            print("Could not confirm cleanup. Retry the clean command with test ID \(id).")
            return false
        }
        print(success ? "PASS protected write, replace, stale write rejection, restart and cleanup." : "Protected test failed.")
        return success
    }
    #endif
}
