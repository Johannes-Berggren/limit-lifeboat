// Compile directly with Sources/LimitLifeboatSharing/*.swift on each test Mac.
// This harness never selects the app's namespace or accepts a credential.
import Foundation

@main
struct DeviceTest {
    static func main() {
        let args = CommandLine.arguments
        guard args.count == 2, let id = UUID(uuidString: args[1]) else { exit(1) }
        let keychain = SharingKeychain(namespace: "com.limitlifeboat.test." + id.uuidString, group: nil, synthetic: true)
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
}
