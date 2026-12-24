import XCTest

/// Renders every screen and state in light, dark and the largest text size, runs Apple's accessibility audit on each,
/// and keeps a screenshot (`scripts/ios-gallery.sh` exports them). `ios-gallery.sh` runs these classes on two simulators
/// side by side, so a new screen goes where it keeps the two about equally long.
/// No audit exceptions: a finding is fixed in the screen it names. Looks are checked here only; the other UI tests
/// check what a screen does.
class GalleryCase: XCTestCase {
    @MainActor func any(_ app: XCUIApplication, _ id: String) -> XCUIElement { app.descendants(matching: .any)[id] }
}

/// The first run, the inbox and what is reached from it.
final class GalleryInboxUITests: GalleryCase {
    @MainActor func test_first_run() throws { try checkVariants("first-run") { $0.buttons["first-run-continue"] } }
    @MainActor func test_first_run_notifications() throws {
        try checkVariants("first-run", name: "first-run-notifications") { app in
            app.buttons["first-run-continue"].tap()
            return app.buttons["first-run-not-now"]
        }
    }
    @MainActor func test_first_run_pair() throws {
        try checkVariants("first-run", name: "first-run-pair") { app in
            app.buttons["first-run-continue"].tap()
            app.buttons["first-run-not-now"].tap()
            XCTAssertTrue(app.buttons["first-run-scan"].waitForExistence(timeout: 10))
            return app.buttons["first-run-later"]
        }
    }
    @MainActor func test_empty() throws { try checkVariants("empty") { $0.staticTexts["inbox-empty-title"] } }
    @MainActor func test_empty_unpaired() throws { try checkVariants("empty-unpaired") { $0.buttons["pair-button"] } }
    @MainActor func test_inbox_mixed() throws { try checkVariants("inbox-mixed") { self.any($0, "inbox-list") } }
    @MainActor func test_inbox_many() throws { try checkVariants("inbox-many") { self.any($0, "inbox-list") } }
    @MainActor func test_notifications_off() throws {
        try checkVariants("notifications-off") { self.any($0, "notifications-off-banner") }
    }
    @MainActor func test_security_explainer() throws {
        try checkVariants("empty", name: "security-explainer") { app in
            let link = self.any(app, "security-explainer-link")
            if link.waitForExistence(timeout: 10) { link.tap() }
            return self.any(app, "security-explainer")
        }
    }
    @MainActor func test_sample() throws {
        try checkVariants("empty-unpaired", name: "sample-request") { app in
            app.buttons["sample-request-button"].tap()
            return self.any(app, "sample-banner")
        }
        try checkVariants("empty-unpaired", name: "sample-answered") { app in
            app.buttons["sample-request-button"].tap()
            app.buttons["sample-approve"].tap()
            return self.any(app, "sample-outcome")
        }
    }
}

/// The request screen in every state.
final class GalleryRequestUITests: GalleryCase {
    @MainActor func test_warning() throws { try checkVariants("request-warning") { $0.buttons["request-approve"] } }
    @MainActor func test_critical() throws { try checkVariants("request-critical") { $0.buttons["request-approve"] } }
    @MainActor func test_sending() throws {
        try checkVariants("request-warning", name: "request-sending", extraArguments: ["-RipcordAnswerSeconds", "60"]) { app in
            app.buttons["request-approve"].tap()
            // The state that stays: the hub is slow and the answer is kept.
            let late = app.descendants(matching: .any).matching(
                NSPredicate(format: "identifier == 'request-sending' AND label CONTAINS 'Still sending'")).firstMatch
            XCTAssertTrue(late.waitForExistence(timeout: 10))
            return late
        }
    }
    @MainActor func test_not_sent() throws {
        try checkVariants("request-warning", name: "request-not-sent", extraArguments: ["-RipcordFixtureFail", "hub"]) { app in
            app.buttons["request-approve"].tap()
            return app.buttons["request-try-now"]
        }
    }
    /// The longest message under a request: what to do when critical answers can't be signed.
    @MainActor func test_not_signed() throws {
        try checkVariants(
            "request-critical", name: "request-not-signed",
            extraArguments: ["-RipcordFixtureFail", "answer", "-RipcordFixtureBiometry", "faceID"]
        ) { app in
            app.buttons["request-approve"].tap()
            return self.any(app, "request-outcome")
        }
    }
    @MainActor func test_answered() throws {
        try checkVariants("request-critical", name: "request-answered") { app in
            app.buttons["request-approve"].tap()
            XCTAssertTrue(self.any(app, "request-state").waitForExistence(timeout: 10))
            return app.buttons["request-next"]
        }
    }
    @MainActor func test_notice() throws { try checkVariants("request-notice") { self.any($0, "request-header") } }
    @MainActor func test_approved() throws { try checkVariants("request-approved") { self.any($0, "request-state") } }
    @MainActor func test_blocked() throws { try checkVariants("request-blocked") { self.any($0, "request-blocked") } }
    @MainActor func test_long() throws { try checkVariants("request-long") { $0.buttons["request-approve"] } }
    @MainActor func test_command() throws { try checkVariants("request-command") { $0.buttons["request-approve"] } }
    @MainActor func test_expiring() throws {
        // 45 s instead of 4, so a slow large-text launch cannot reach the expiry first; still the last minute.
        try checkVariants("request-expiring", extraArguments: ["-RipcordExpiringSeconds", "45"]) { $0.buttons["request-approve"] }
    }
    @MainActor func test_cold() throws {
        // The first load takes a minute here, so the waiting state stays on screen for the audit.
        try checkVariants("request-cold", extraArguments: ["-RipcordColdDelayMs", "60000"]) { self.any($0, "route-loading") }
    }
    @MainActor func test_missing() throws { try checkVariants("request-missing") { $0.buttons["route-back-to-inbox"] } }
}

/// Pairing, and the scanner without a camera.
final class GalleryPairingUITests: GalleryCase {
    @MainActor func test_pair_start() throws { try checkVariants("pair-start") { $0.buttons["pair-scan-button"] } }
    @MainActor func test_pair_code() throws { try checkVariants("pair-code") { $0.staticTexts["pair-code"] } }
    @MainActor func test_pair_paired() throws { try checkVariants("pair-paired") { $0.staticTexts["pair-paired"] } }
    @MainActor func test_pair_failed() throws { try checkVariants("pair-failed") { $0.staticTexts["pair-error"] } }
    @MainActor func test_scanner_denied() throws {
        try checkVariants("pair-start", name: "scanner-denied", extraArguments: ["-RipcordScannerAccess", "denied"]) { app in
            app.buttons["pair-scan-button"].tap()
            XCTAssertTrue(app.buttons["scanner-paste-instead"].waitForExistence(timeout: 10))
            return app.buttons["scanner-open-settings"]
        }
    }
}

/// Settings and what is reached from it.
final class GallerySettingsUITests: GalleryCase {
    @MainActor func test_settings() throws {
        try checkVariants("settings-paired") { app in
            app.buttons["settings-button"].tap()
            return app.textFields["device-name-field"]
        }
    }
    @MainActor func test_settings_notification_gaps() throws {
        let gaps = ["-RipcordFixtureNotifications", "timeSensitive,lockScreen,banners,sounds"]
        try checkVariants("settings-paired", name: "settings-notification-gaps", extraArguments: gaps) { app in
            app.buttons["settings-button"].tap()
            let last = app.buttons["settings-open-notification-settings"]
            scroll(app, to: last)
            return last
        }
    }
    @MainActor func test_settings_notifications_off() throws {
        try checkVariants("notifications-off", name: "settings-notifications-off") { app in
            app.buttons["settings-button"].tap()
            return app.buttons["settings-open-notification-settings"]
        }
    }
    @MainActor func test_about() throws {
        try checkVariants("settings-paired", name: "about") { app in
            app.buttons["settings-button"].tap()
            let about = app.buttons["about-link"]
            if !about.waitForExistence(timeout: 5) { app.swipeUp() }
            about.tap()
            return app.staticTexts["about-endorsement"]
        }
    }
    @MainActor func test_paired_computer() throws {
        try checkVariants("settings-paired", name: "paired-computer-detail") { app in
            app.buttons["settings-button"].tap()
            let row = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'paired-computer-'")).firstMatch
            if row.waitForExistence(timeout: 5) { row.tap() }
            return app.buttons["remove-sender"]
        }
    }
}
