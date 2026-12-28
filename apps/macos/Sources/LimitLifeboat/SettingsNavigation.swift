import SwiftUI

enum SettingsPage: String, CaseIterable, Identifiable {
    enum Category: String, CaseIterable {
        case app = "App"
        case usage = "Usage"
        case integrations = "Integrations"
    }

    case general = "General"
    case notifications = "Notifications"
    case updates = "Updates & Data"
    case switching = "Switching"
    case budget = "Budget Mode"
    case sessions = "Sessions & Memory"
    case pi = "Pi · ChatGPT"
    case browser = "Claude in Chrome"
    case commandLine = "Command Line"
    case trustedMacs = "Trusted Macs"

    var id: Self { self }

    var category: Category {
        switch self {
        case .general, .notifications, .updates: .app
        case .switching, .budget, .sessions: .usage
        case .pi, .browser, .commandLine, .trustedMacs: .integrations
        }
    }

    var icon: (symbol: String, color: Color) {
        switch self {
        case .general: ("gearshape.fill", .gray)
        case .notifications: ("bell.fill", .red)
        case .updates: ("arrow.down.circle.fill", .blue)
        case .switching: ("arrow.left.arrow.right", .blue)
        case .budget: ("leaf.fill", .green)
        case .sessions: ("memorychip", .purple)
        case .pi: ("pi", .teal)
        case .browser: ("globe", .orange)
        case .commandLine: ("terminal.fill", .indigo)
        case .trustedMacs: ("laptopcomputer", .blue)
        }
    }

    private var keywords: String {
        switch self {
        case .general: "launch at login startup refresh usage interval menu bar preview appearance icon only compact account details show organization names draw curves gauges"
        case .notifications: "alerts warn quota reset included usage limits weekly digest summary 5-hour sessions window banners memory guard low prompt cache idle runway shortfall"
        case .updates: "version automatically check for updates usage history export csv logs copy diagnostics troubleshooting"
        case .switching: "automatically switch cli claude code codex accounts priority limits quota runway parking unstarred hook sessions"
        case .budget: "claude code model quality balanced frugal effort cheaper suggestions"
        case .sessions: "show 30-minute graph guard hold new critical hooks approval claude code codex"
        case .pi: "codex follow switching switches accounts add update save current login keychain forget sign in"
        case .browser: "extension stay connected switching accounts browser connection login sign in mcp server"
        case .commandLine: "cli terminal tools install the limit-lifeboat command show usage status line statusline claude code"
        case .trustedMacs: "online share sharing pair delivery account token passkey sign in trusted macs manual codes"
        }
    }

    static func matching(_ query: String, hasPi: Bool, hasTool: Bool, hasVault: Bool) -> [Self] {
        let terms = query.split(whereSeparator: \.isWhitespace)
        return allCases.filter { page in
            guard page != .pi || hasPi, page != .commandLine || hasTool,
                  page != .trustedMacs || hasVault else { return false }
            let index = "\(page.rawValue) \(page.category.rawValue) \(page.keywords)"
            return terms.allSatisfy { index.localizedCaseInsensitiveContains(String($0)) }
        }
    }
}

struct SettingsSidebar: View {
    let pages: [SettingsPage]
    let notificationWarning: Bool
    @Binding var selection: SettingsPage
    @Binding var query: String

    var body: some View {
        VStack(spacing: DS.Spacing.sm) {
            HStack(spacing: DS.Spacing.tight) {
                Image(systemName: "magnifyingglass")
                    .foregroundStyle(.secondary)
                    .accessibilityHidden(true)
                TextField("Search settings", text: $query)
                    .accessibilityLabel("Search settings")
                    .textFieldStyle(.plain)
                    .onExitCommand { query = "" }
                if !query.isEmpty {
                    Button { query = "" } label: {
                        Image(systemName: "xmark.circle.fill")
                            .foregroundStyle(.secondary)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Clear search")
                }
            }
            .padding(.horizontal, 9)
            .frame(height: 30)
            .background(.quaternary.opacity(0.6), in: RoundedRectangle(cornerRadius: DS.Radius.small))
            .padding(.horizontal, DS.Spacing.md)
            .padding(.top, DS.Spacing.lg)

            List(selection: Binding<SettingsPage?>(
                get: { selection }, set: { if let page = $0 { selection = page } }
            )) {
                ForEach(SettingsPage.Category.allCases, id: \.self) { category in
                    let results = pages.filter { $0.category == category }
                    if !results.isEmpty {
                        Section(category.rawValue) {
                            ForEach(results) { page in
                                HStack(spacing: 9) {
                                    Image(systemName: page.icon.symbol)
                                        .font(.system(size: 13, weight: .semibold))
                                        .foregroundStyle(.white)
                                        .frame(width: 23, height: 23)
                                        .background(page.icon.color.gradient, in: RoundedRectangle(cornerRadius: 6))
                                        .accessibilityHidden(true)
                                    Text(page.rawValue)
                                    if page == .notifications && notificationWarning {
                                        Spacer()
                                        Image(systemName: "exclamationmark.triangle.fill")
                                            .foregroundStyle(DS.warning)
                                            .accessibilityLabel("Notifications need attention")
                                    }
                                }
                                .padding(.vertical, 3)
                                .tag(page)
                            }
                        }
                    }
                }
            }
            .listStyle(.sidebar)
            .scrollContentBackground(.hidden)
            // Replace filtered outlines as a unit. Expanding sections while
            // AppKit is updating the selected row can re-enter its delegate.
            .id(pages)
        }
        .frame(width: 212)
        .background(.regularMaterial)
    }
}
