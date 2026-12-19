import LimitLifeboatAppWorkflows
import SwiftUI

extension NotificationDelivery {
    /// Nil when there is nothing to warn about.
    var warningTitle: String? {
        switch self {
        case .allowed: nil
        case .notAnswered: "Notifications aren't allowed yet"
        case .blocked: "Notifications are turned off"
        case .bannersOff: "Notification banners are turned off"
        }
    }

    var warningDetail: String? {
        switch self {
        case .allowed:
            nil
        case .notAnswered:
            "macOS is waiting for your answer. Until you allow them, you won't be told when a limit is close, when the app switches accounts, or when a saved login expires."
        case .blocked:
            "macOS is blocking them, so you won't be told when a limit is close, when the app switches accounts, or when a saved login expires."
        case .bannersOff:
            "macOS delivers them without showing them on screen, so it's easy to miss that a limit is close, that the app switched accounts, or that a saved login expired."
        }
    }
}

/// The menu's dismissible notice. Settings shows `NotificationSettingsWarning`.
struct NotificationNoticeView: View {
    let delivery: NotificationDelivery
    var openSystemSettings: () -> Void
    var dismiss: () -> Void

    var body: some View {
        if let title = delivery.warningTitle, let detail = delivery.warningDetail {
            VStack(alignment: .leading, spacing: DS.Spacing.sm) {
                HStack(spacing: DS.Spacing.sm) {
                    Image(systemName: "bell.slash")
                        .foregroundStyle(DS.warning)
                        .accessibilityHidden(true)
                    Text(title).font(.subheadline.weight(.semibold)).foregroundStyle(.primary)
                    Spacer()
                    Button(action: dismiss) { Image(systemName: "xmark") }
                        .buttonStyle(.borderless)
                        .help("Hide until notifications are working again")
                        .accessibilityLabel("Dismiss notification warning")
                }
                Text(detail)
                Button("Open System Settings…", action: openSystemSettings)
                    .buttonStyle(.bordered).controlSize(.small)
            }
            .font(.caption)
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
            .modifier(ConnectionNoticeSurface(tint: DS.warning))
            .accessibilityElement(children: .contain)
        }
    }
}

/// Always present in Settings while notifications don't reach the user.
struct NotificationSettingsWarning: View {
    let delivery: NotificationDelivery
    var openSystemSettings: () -> Void

    var body: some View {
        if let title = delivery.warningTitle, let detail = delivery.warningDetail {
            VStack(alignment: .leading, spacing: DS.Spacing.sm) {
                StatusBanner(
                    text: "\(title). \(detail)",
                    systemImage: "bell.slash",
                    color: DS.warning
                )
                Button("Open System Settings…", action: openSystemSettings)
            }
        }
    }
}
