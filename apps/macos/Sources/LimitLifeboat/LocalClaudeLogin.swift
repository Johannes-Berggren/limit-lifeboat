import Foundation

/// Pass only a conservative, provider-reported email to Claude's own login.
/// A hint never identifies a membership or determines which profile is saved.
struct LocalClaudeLogin {
    let email: String?

    init(email: String?) {
        // The native app also uses this value in a private .command file.
        // Fall back to the ordinary prompt for unusual addresses, options,
        // whitespace or anything outside this shell-safe ASCII subset.
        if let email, email.utf8.count <= 254,
           email.range(of: #"\A[a-zA-Z0-9][a-zA-Z0-9._+-]*@[a-zA-Z0-9-]+(\.[a-zA-Z0-9-]+)+\z"#,
                       options: .regularExpression) != nil {
            self.email = email
        } else {
            self.email = nil
        }
    }

    func arguments(help: Data?) -> [String] {
        let plain = ["auth", "login"]
        guard let email, let help,
              String(decoding: help, as: UTF8.self).split(whereSeparator: \.isWhitespace).contains("--email")
        else { return plain }
        return plain + ["--email", email]
    }

    /// Only used in a private, self-removing script. Keep emails out of
    /// interactive shell history, AppleScript, the clipboard and app logs.
    var prefilledCommand: String? {
        guard let email else { return nil }
        return """
        if claude auth login --help 2>/dev/null | /usr/bin/grep -Eq -- '(^|[[:space:]])--email([[:space:]]|$)'; then
          claude auth login --email '\(email)'
        else
          claude auth login
        fi
        """
    }

    static func membershipNote(label: String, plan: String?, organization: String?) -> String {
        let parts = [label, plan, organization].compactMap { value -> String? in
            guard let value else { return nil }
            let excluded = CharacterSet.controlCharacters.union(.newlines)
            let clean = String(value.unicodeScalars.prefix(96).filter { !excluded.contains($0) })
                .trimmingCharacters(in: .whitespaces)
            return clean.isEmpty ? nil : clean
        }
        return parts.joined(separator: " · ")
    }
}
