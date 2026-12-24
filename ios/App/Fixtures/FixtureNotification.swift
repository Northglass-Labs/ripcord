#if DEBUG
import UIKit
import UserNotifications

/// `-RipcordNotifyAfter <seconds>`: the app posts one notification of its own that long after it left the screen, so a UI
/// test can tap a real one. The system hands a tap on it to the app exactly as it does for a push. Debug builds only.
///
/// Not after launch: how long a test takes to leave the app depends on the Mac and on whether iOS asks for permission, and
/// while the app is open it shows nothing for a request it does not know.
enum FixtureNotification {
    /// The title the UI test looks for.
    static let title = "Fixture notification"

    static func postIfAsked(defaults: UserDefaults = .standard) {
        let delay = defaults.double(forKey: "RipcordNotifyAfter")
        guard delay > 0 else { return }
        Task {
            let center = UNUserNotificationCenter.current()
            guard (try? await center.requestAuthorization(options: [.alert, .sound, .badge])) == true else { return }
            let left = NotificationCenter.default.notifications(named: UIApplication.didEnterBackgroundNotification)
            for await _ in left.map({ _ in true }) { break }
            let content = UNMutableNotificationContent()
            content.title = title
            content.body = "Posted for a test"
            try? await center.add(
                UNNotificationRequest(
                    identifier: "ripcord-fixture", content: content,
                    trigger: UNTimeIntervalNotificationTrigger(timeInterval: delay, repeats: false)))
        }
    }

    /// `-RipcordOpenAfter <seconds>`: that long after launch the app shows the critical request, whatever is open, as a
    /// tap on its notification does.
    @MainActor static func openIfAsked(_ model: AppModel, defaults: UserDefaults = .standard) {
        let delay = defaults.double(forKey: "RipcordOpenAfter")
        guard delay > 0 else { return }
        Task {
            try? await Task.sleep(for: .seconds(delay))
            model.show(itemID: Fixtures.openedItemID(for: .requestCritical))
        }
    }
}
#endif
