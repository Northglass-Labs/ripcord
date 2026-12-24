import XCTest

/// Opening Ripcord from a notification, the way most requests are reached. The app posts the notification itself, some
/// seconds after it left the screen (`-RipcordNotifyAfter`, Debug builds only); the system delivers the tap as it does
/// for a push.
final class NotificationUITests: XCTestCase {
    override func setUp() {
        continueAfterFailure = false
    }

    @MainActor
    func test_a_tapped_notification_opens_the_app_from_the_background() {
        let app = launchFixture("inbox-mixed", extraArguments: ["-RipcordNotifyAfter", "2"])
        allowNotificationsIfAsked(timeout: 3)
        XCUIDevice.shared.press(.home)
        tapNotificationBanner(timeout: 20)
        assertOpensAndStaysOpen(app)
    }

    @MainActor
    func test_a_tapped_notification_opens_the_app_when_it_was_closed() {
        let app = launchFixture("inbox-mixed", extraArguments: ["-RipcordNotifyAfter", "6"])
        allowNotificationsIfAsked(timeout: 3)
        XCUIDevice.shared.press(.home)
        // The app hands the notification to the system as it leaves the screen; it needs a moment before it is closed.
        XCTAssertFalse(app.wait(for: .notRunning, timeout: 2))
        app.terminate()
        tapNotificationBanner(timeout: 20)
        assertOpensAndStaysOpen(app)
    }

    @MainActor
    func test_a_notification_tapped_in_notification_center_opens_the_app_when_it_was_closed() {
        let app = launchFixture("inbox-mixed", extraArguments: ["-RipcordNotifyAfter", "6"])
        allowNotificationsIfAsked(timeout: 3)
        XCUIDevice.shared.press(.home)
        XCTAssertFalse(app.wait(for: .notRunning, timeout: 2))
        app.terminate()
        tapInNotificationCenter(app, titled: "Fixture notification", timeout: 20)
        assertOpensAndStaysOpen(app)
    }
}
