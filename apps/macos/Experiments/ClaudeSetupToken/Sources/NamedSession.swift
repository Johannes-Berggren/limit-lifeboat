import Foundation

/// One terminal session, with no implicit selection or connection to saved profiles.
struct NamedSession {
    private var tokens = [String: String]()

    static let help = "Commands: add NAME, list, run NAME, replace NAME, remove NAME, quit"

    mutating func interact(turn: ClaudeTurn, readToken: () -> String?) {
        switch turn.mode {
        case .live:
            print("Each run sends one prompt to Claude Code (Haiku) and can use subscription quota.")
        case .fixture:
            print("Offline test. Only built-in synthetic values and a fixed prompt can be sent.")
        }
        print("Names are unverified. Tokens stay in this session until removed or you quit.")
        print(Self.help)
        while true {
            print("lifeboat> ", terminator: "")
            fflush(stdout)
            guard let line = readLine(), line != "quit" else { return }
            let output = handle(line, input: {
                switch turn.mode {
                case .live: return readToken()
                case .fixture: return SyntheticToken(rawValue: readLine() ?? "")?.value
                }
            }, launch: { name, token in
                let prompt: String
                switch turn.mode {
                case .live:
                    print("Prompt for \(name) (unverified)> ", terminator: "")
                    fflush(stdout)
                    guard let input = readLine() else { throw ClaudeTurn.Failure.invalidInput }
                    prompt = input
                case .fixture: prompt = "fixture"
                }
                return try turn.run(token: token, prompt: prompt)
            })
            print(output)
        }
    }

    mutating func handle(
        _ line: String, input: () -> String?, launch: (String, String) throws -> String
    ) -> String {
        let fields = line.split(separator: " ")
        if fields == ["list"] {
            return tokens.isEmpty ? "No names." : tokens.keys.sorted().map { "\($0) (unverified)" }.joined(separator: "\n")
        }
        guard fields.count == 2 else { return Self.help }
        let name = String(fields[1])
        guard name.wholeMatch(of: #/[a-z][a-z0-9._-]{0,47}/#) != nil, !name.contains("sk-ant-")
        else { return "Use a short lowercase name beginning with a letter, such as work or personal." }

        switch fields[0] {
        case "add", "replace":
            let replacing = fields[0] == "replace"
            guard replacing == (tokens[name] != nil) else {
                return replacing ? "Unknown name." : "Name in use. Use replace to change its token."
            }
            guard let token = input(), SetupTokenCheck.isPlausible(token) else {
                return "Invalid setup token. Nothing changed."
            }
            tokens[name] = token
            return "\(replacing ? "Replaced" : "Added") \(name) (unverified)."
        case "remove":
            guard tokens.removeValue(forKey: name) != nil else { return "Unknown name." }
            return "Removed \(name) locally. The provider authorization is unchanged."
        case "run":
            guard let token = tokens[name] else { return "Unknown name." }
            do {
                let result = try launch(name, token)
                return "Claude [\(name), unverified]\n\(result)"
            } catch ClaudeTurn.Failure.rejected {
                tokens.removeValue(forKey: name)
                return "Credential rejected. Removed \(name) from this session. No fallback."
            } catch ClaudeTurn.Failure.conflict {
                return "Claude Code did not confirm setup token selection. No prompt sent."
            } catch ClaudeTurn.Failure.invalidInput {
                return "Enter a nonempty prompt of up to 2048 bytes without credentials."
            } catch {
                return "Could not complete the turn. No fallback."
            }
        default:
            return Self.help
        }
    }

}

enum SyntheticToken: String, CaseIterable {
    case personal, team, refused
    var value: String { "sk-ant-oat01-fixture-\(rawValue)" }
}
