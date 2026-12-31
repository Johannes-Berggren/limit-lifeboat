import Foundation

public enum ApplicationVariantError: Error, LocalizedError, Equatable {
    case invalidConfiguration(variant: String?, bundleIdentifier: String?)

    public var errorDescription: String? {
        switch self {
        case .invalidConfiguration(let variant, let bundleIdentifier):
            return "The app bundle has an invalid runtime configuration "
                + "(variant: \(variant ?? "missing"), bundle: \(bundleIdentifier ?? "missing")). "
                + "Rebuild or reinstall Limit Lifeboat."
        }
    }
}

/// Selects one complete app-owned namespace. Development builds deliberately
/// start empty so they cannot read, migrate, update, or register login items on
/// behalf of the installed distribution app.
public enum ApplicationVariant: String, CaseIterable, Sendable {
    public static let infoDictionaryKey = "LimitLifeboatAppVariant"

    case development
    case distribution

    public var bundleIdentifier: String {
        switch self {
        case .development:
            return "com.limitlifeboat.app.dev"
        case .distribution:
            return "com.limitlifeboat.app"
        }
    }

    public var displayName: String {
        switch self {
        case .development:
            return "Limit Lifeboat Dev"
        case .distribution:
            return "Limit Lifeboat"
        }
    }

    public var credentialService: String {
        switch self {
        case .development:
            return "com.limitlifeboat.app.dev.credentials"
        case .distribution:
            return "com.limitlifeboat.app.credentials"
        }
    }

    public var applicationSupportDirectoryName: String {
        switch self {
        case .development:
            return "LimitLifeboat-Dev"
        case .distribution:
            return "LimitLifeboat"
        }
    }

    public var supportsUpdates: Bool {
        self == .distribution
    }

    public var supportsLaunchAtLogin: Bool {
        self == .distribution
    }

    /// Claude Code and Codex hooks live in the providers' shared config, so a
    /// hook pointing elsewhere may belong to the installed app. A development
    /// build must not take it over just by launching.
    public var repairsProviderHooksAtLaunch: Bool {
        self == .distribution
    }

    /// The ~/.local/bin link is shared too, and may belong to the installed
    /// app. A development build only ever changes it from Settings.
    public var repointsCommandLinkAtLaunch: Bool {
        self == .distribution
    }

    /// A Claude refresh token works once, and a development build saves copies
    /// of the same logins as the installed app. Renewing one on its own could
    /// log the installed app out, so it only does that when asked to.
    public var renewsIdleClaudeLogins: Bool {
        self == .distribution
    }

    /// Marks the menu bar item, which otherwise looks just like the installed
    /// app's.
    public var menuBarTag: String? {
        self == .development ? "DEV" : nil
    }

    public var allowsLegacyMigration: Bool {
        self == .distribution
    }

    /// Unbundled tools and tests are development builds. A real app bundle,
    /// however, must declare a matching known variant and bundle identifier;
    /// a mismatch fails closed rather than touching either credential store.
    public static func resolve(
        declaredVariant: String?,
        bundleIdentifier: String?
    ) throws -> ApplicationVariant {
        if declaredVariant == nil, bundleIdentifier == nil {
            return .development
        }

        guard let declaredVariant,
              let variant = ApplicationVariant(rawValue: declaredVariant),
              bundleIdentifier == variant.bundleIdentifier else {
            throw ApplicationVariantError.invalidConfiguration(
                variant: declaredVariant,
                bundleIdentifier: bundleIdentifier
            )
        }
        return variant
    }

    public static func resolve(bundle: Bundle = .main) throws -> ApplicationVariant {
        try resolve(
            declaredVariant: bundle.object(forInfoDictionaryKey: infoDictionaryKey) as? String,
            bundleIdentifier: bundle.bundleIdentifier
        )
    }

    /// Safe default for feature gates reached from code that cannot throw.
    /// Invalid or unbundled configurations receive development restrictions.
    public static var current: ApplicationVariant {
        (try? resolve()) ?? .development
    }
}
