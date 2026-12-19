import AppKit
import Foundation
import LimitLifeboatAppWorkflows
import LimitLifeboatCore
import UserNotifications

/// Reads whether macOS shows the app's notifications, for the notices in the
/// menu and in Settings. macOS does not announce changes, so the state is
/// re-read whenever one of those surfaces comes into view.
@MainActor
final class NotificationPermissionModel: ObservableObject {
    @Published private(set) var notice: NotificationNoticeState

    private let defaults: UserDefaults
    private let readDelivery: @Sendable () async -> NotificationDelivery?
    nonisolated static let dismissedKey = "notificationNoticeDismissed"

    init(
        defaults: UserDefaults = .standard,
        readDelivery: @escaping @Sendable () async -> NotificationDelivery? = NotificationPermissionModel.systemDelivery
    ) {
        self.defaults = defaults
        self.readDelivery = readDelivery
        notice = NotificationNoticeState(isDismissed: defaults.bool(forKey: Self.dismissedKey))
    }

    func refresh() {
        Task { await refreshNow() }
    }

    func refreshNow() async {
        guard let delivery = await readDelivery() else { return }
        if delivery != notice.delivery {
            AppLog.notifications.notice("Notification delivery: \(delivery.rawValue, privacy: .public)")
        }
        update { $0.record(delivery) }
    }

    func dismissNotice() {
        update { $0.dismiss() }
    }

    /// Opens this app's page under System Settings › Notifications.
    func openSystemSettings() {
        guard let bundleID = Bundle.main.bundleIdentifier else { return }
        if notice.delivery == .notAnswered {
            // Ask again as well: macOS lists an app there once it has asked.
            UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) { [weak self] _, _ in
                Task { @MainActor [weak self] in self?.refresh() }
            }
        }
        guard let url = Self.systemSettingsURL(bundleID: bundleID) else { return }
        NSWorkspace.shared.open(url)
    }

    nonisolated static func systemSettingsURL(bundleID: String) -> URL? {
        URL(string: "x-apple.systempreferences:com.apple.Notifications-Settings.extension?id=\(bundleID)")
    }

    private func update(_ change: (inout NotificationNoticeState) -> Void) {
        var updated = notice
        change(&updated)
        guard updated != notice else { return }
        if updated.isDismissed != notice.isDismissed {
            defaults.set(updated.isDismissed, forKey: Self.dismissedKey)
        }
        notice = updated
    }

    /// UNUserNotificationCenter requires a real bundle; an unbundled
    /// `swift run` has no reading to offer.
    private nonisolated static let systemDelivery: @Sendable () async -> NotificationDelivery? = {
        guard Bundle.main.bundleIdentifier != nil else { return nil }
        return await withCheckedContinuation { continuation in
            UNUserNotificationCenter.current().getNotificationSettings { settings in
                continuation.resume(returning: NotificationDelivery(
                    authorizationStatus: settings.authorizationStatus,
                    alertSetting: settings.alertSetting,
                    alertStyle: settings.alertStyle
                ))
            }
        }
    }
}
