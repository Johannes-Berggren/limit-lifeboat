import UserNotifications

/// Whether macOS will actually show the app's notifications.
///
/// The app posts notifications without hearing back whether anyone saw them,
/// so a blocked permission is otherwise silent: an account switches or a saved
/// login expires, and nothing appears.
package enum NotificationDelivery: String, Sendable, Equatable {
    case allowed
    /// macOS has not had an answer yet. Its question is itself a banner, which
    /// is easy to miss, and nothing is delivered until it is answered.
    case notAnswered
    /// Turned off in System Settings, or declined when macOS asked.
    case blocked
    /// Allowed, but delivered without appearing on screen.
    case bannersOff

    package init(
        authorizationStatus: UNAuthorizationStatus,
        alertSetting: UNNotificationSetting,
        alertStyle: UNAlertStyle
    ) {
        switch authorizationStatus {
        case .denied:
            self = .blocked
        case .notDetermined:
            // The alert style reads as "none" until macOS has an answer, so
            // it says nothing yet.
            self = .notAnswered
        default:
            self = alertSetting == .disabled || alertStyle == .none ? .bannersOff : .allowed
        }
    }

    package var needsAttention: Bool { self != .allowed }
}

/// Whether the menu shows its notice about `NotificationDelivery`.
///
/// Turning notifications off can be deliberate, so dismissing the notice keeps
/// it away until notifications have worked again. Settings always shows the
/// state, dismissed or not.
package struct NotificationNoticeState: Sendable, Equatable {
    /// Nil until the first reading, and where macOS offers none.
    package private(set) var delivery: NotificationDelivery?
    package private(set) var isDismissed: Bool

    package init(delivery: NotificationDelivery? = nil, isDismissed: Bool) {
        self.delivery = delivery
        self.isDismissed = isDismissed
    }

    package var showsInMenu: Bool {
        delivery?.needsAttention == true && !isDismissed
    }

    package mutating func record(_ delivery: NotificationDelivery) {
        self.delivery = delivery
        if !delivery.needsAttention { isDismissed = false }
    }

    package mutating func dismiss() {
        isDismissed = true
    }
}
