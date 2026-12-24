import UserNotifications

/// Whether Ripcord's notifications can reach the lock screen.
enum NotificationStatus: Equatable {
    /// Allowed (also provisional and ephemeral).
    case allowed
    /// The person turned them off.
    case off
    /// Not asked yet; the first pairing asks.
    case notAsked

    static func from(_ status: UNAuthorizationStatus) -> NotificationStatus {
        switch status {
        case .authorized, .provisional, .ephemeral: .allowed
        case .denied: .off
        case .notDetermined: .notAsked
        @unknown default: .notAsked
        }
    }
}

/// A notification setting that is off and can make a person miss a request although notifications are allowed; the most
/// serious first.
enum NotificationGap: String, CaseIterable {
    case timeSensitive, lockScreen, banners, sounds

    /// What it costs, for Settings.
    var text: String {
        switch self {
        case .timeSensitive: "Time Sensitive is off, so a Focus such as Do Not Disturb can hide a request."
        case .lockScreen: "The Lock Screen is off, so you see no request there."
        case .banners: "Banners are off, so nothing appears while you use this iPhone."
        case .sounds: "Sounds are off, so a request arrives in silence."
        }
    }

    /// Those that are off. One this iPhone does not have is not off.
    static func all(
        timeSensitive: UNNotificationSetting, lockScreen: UNNotificationSetting, banners: UNNotificationSetting,
        sounds: UNNotificationSetting
    ) -> [NotificationGap] {
        let settings: [(NotificationGap, UNNotificationSetting)] = [
            (.timeSensitive, timeSensitive), (.lockScreen, lockScreen), (.banners, banners), (.sounds, sounds),
        ]
        return settings.filter { $0.1 == .disabled }.map(\.0)
    }
}
