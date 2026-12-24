import XCTest

final class SettingsUITests: XCTestCase {
    override func setUp() {
        continueAfterFailure = false
    }

    @MainActor
    private func openSettings(_ app: XCUIApplication) {
        let settings = app.buttons["settings-button"]
        XCTAssertTrue(settings.waitForExistence(timeout: 10))
        settings.tap()
        XCTAssertTrue(app.textFields["device-name-field"].waitForExistence(timeout: 5))
    }

    @MainActor
    private func waitUntilGone(_ element: XCUIElement, timeout: TimeInterval = 5) -> Bool {
        let gone = XCTNSPredicateExpectation(predicate: NSPredicate(format: "exists == false"), object: element)
        return XCTWaiter().wait(for: [gone], timeout: timeout) == .completed
    }

    /// iOS tells an app only "iPhone", so the person types the name. A field in a row reads like a fact: the line below it
    /// says that a tap changes it, the pencil at its end starts typing, and leaving the screen keeps what was typed.
    @MainActor
    func test_the_name_of_this_iphone_says_that_it_can_be_changed_and_is_kept() {
        let app = launchFixture("settings-paired")
        openSettings(app)
        let hint = "Tap to change it. Computers you pair from now on show this name."
        XCTAssertTrue(app.staticTexts[hint].exists, "nothing says that the name can be changed")
        typeOverName(app, field: "device-name-field", with: "Blue phone")
        // Twice: leaving the screen must not write back an older name either.
        for _ in 0..<2 {
            app.navigationBars.buttons.firstMatch.tap()
            openSettings(app)
            XCTAssertEqual(app.textFields["device-name-field"].value as? String, "Blue phone", "the new name was lost")
        }
    }

    @MainActor
    func test_about_links_open_the_site() {
        let app = launchFixture("settings-paired", extraArguments: ["-RipcordRecordOpenedURLs"])
        openSettings(app)
        let about = app.buttons["about-link"]
        if !about.waitForExistence(timeout: 5) { app.swipeUp() }
        about.tap()
        let opened = app.staticTexts["fixture-opened-url"]
        XCTAssertTrue(opened.waitForExistence(timeout: 5))
        XCTAssertEqual(opened.label, "none")
        let expected = [
            ("about-privacy-policy", "https://getripcord.app/privacy"),
            ("about-security", "https://getripcord.app/security"),
            ("about-support", "https://getripcord.app/support"),
        ]
        for (id, url) in expected {
            let link = app.descendants(matching: .any)[id]
            if !link.waitForExistence(timeout: 5) || !link.isHittable { app.swipeUp() }
            XCTAssertTrue(link.waitForExistence(timeout: 5), "\(id) is missing")
            link.tap()
            let shown = NSPredicate(format: "label == %@", url)
            let reads = XCTNSPredicateExpectation(predicate: shown, object: opened)
            XCTAssertEqual(XCTWaiter().wait(for: [reads], timeout: 5), .completed, "\(id) opened \(opened.label)")
        }
    }

    @MainActor
    func test_the_chosen_appearance_applies_at_once_everywhere_and_is_kept() {
        // No launch argument for it: what counts here is the choice made in Settings.
        let app = launchFixture("settings-paired", appearance: nil)
        openSettings(app)
        choose("dark", app)
        XCTAssertTrue(isDark(app), "Settings stayed light")
        app.terminate()
        app.launch()
        XCTAssertTrue(app.buttons["settings-button"].waitForExistence(timeout: 10))
        XCTAssertTrue(isDark(app), "the choice was forgotten")
        // A sheet is presented over the app and has to follow the choice as well.
        app.buttons["pair-toolbar-button"].tap()
        XCTAssertTrue(app.buttons["pair-cancel"].waitForExistence(timeout: 5))
        XCTAssertTrue(isDark(app), "the pairing sheet is light")
        app.buttons["pair-cancel"].tap()
        openSettings(app)
        choose("light", app)
        XCTAssertFalse(isDark(app), "Settings stayed dark")
        choose("system", app)
    }

    @MainActor
    private func choose(_ appearance: String, _ app: XCUIApplication) {
        let row = app.buttons["appearance-\(appearance)"]
        XCTAssertTrue(row.waitForExistence(timeout: 5), "no \(appearance) row")
        row.tap()
        XCTAssertTrue(row.isSelected, "\(appearance) is not marked as chosen")
    }

    @MainActor
    func test_settings_shows_notifications_off_with_open_settings() {
        let app = launchFixture("notifications-off")
        openSettings(app)
        let row = app.descendants(matching: .any)["settings-notifications"]
        XCTAssertTrue(row.waitForExistence(timeout: 5))
        XCTAssertTrue(row.label.contains("Off"), "the row reads \(row.label)")
        XCTAssertTrue(app.buttons["settings-open-notification-settings"].exists)
    }

    @MainActor
    func test_settings_says_what_can_hide_a_request() {
        let app = launchFixture("settings-paired", extraArguments: ["-RipcordFixtureNotifications", "timeSensitive,sounds"])
        openSettings(app)
        let gap = { (name: String) in app.descendants(matching: .any)["notification-gap-\(name)"] }
        XCTAssertTrue(gap("timeSensitive").waitForExistence(timeout: 5))
        XCTAssertTrue(gap("timeSensitive").label.contains("Focus"), "it reads \(gap("timeSensitive").label)")
        XCTAssertTrue(gap("sounds").exists)
        XCTAssertFalse(gap("lockScreen").exists || gap("banners").exists, "it names something that is on")
        XCTAssertTrue(app.buttons["settings-open-notification-settings"].exists)
    }

    @MainActor
    func test_remove_sender_asks_first() {
        let app = launchFixture("settings-paired")
        openSettings(app)
        let row = app.buttons["paired-computer-sender-studio"]
        XCTAssertTrue(row.waitForExistence(timeout: 5))
        row.tap()
        let remove = app.buttons["remove-sender"]
        XCTAssertTrue(remove.waitForExistence(timeout: 5))
        remove.tap()
        let confirm = app.buttons["Remove studio mac"]
        XCTAssertTrue(confirm.waitForExistence(timeout: 5), "no confirmation appeared")
        // Leave the confirmation without confirming: on this device it is a popover, dismissed by a tap outside it.
        let outside = app.otherElements["PopoverDismissRegion"]
        if outside.exists { outside.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.9)).tap() }
        else { app.buttons["Cancel"].tap() }
        XCTAssertTrue(waitUntilGone(confirm), "the confirmation stayed")
        XCTAssertTrue(remove.exists, "cancelling left the detail screen")
        app.navigationBars.buttons.firstMatch.tap()
        XCTAssertTrue(app.buttons["paired-computer-sender-studio"].waitForExistence(timeout: 5), "the row is gone")
    }

    @MainActor
    func test_clear_history_keeps_waiting_requests() {
        let app = launchFixture("inbox-mixed")
        let waiting = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'inbox-row-'"))
        XCTAssertTrue(waiting.firstMatch.waitForExistence(timeout: 10))
        let before = waiting.count
        XCTAssertGreaterThan(before, 0)
        app.buttons["settings-button"].tap()
        let clear = app.buttons["clear-history"]
        XCTAssertTrue(clear.waitForExistence(timeout: 5))
        clear.tap()
        let confirm = app.sheets.buttons["Clear history"].exists ? app.sheets.buttons["Clear history"] : app.buttons.matching(identifier: "Clear history").element(boundBy: 1)
        XCTAssertTrue(confirm.waitForExistence(timeout: 5))
        confirm.tap()
        app.navigationBars.buttons.firstMatch.tap()
        XCTAssertTrue(waiting.firstMatch.waitForExistence(timeout: 5), "the waiting cards are gone")
        XCTAssertFalse(app.descendants(matching: .any)["inbox-group-last"].exists, "a history section is left")
    }
}

extension SettingsUITests {
    @MainActor
    func test_failed_remove_shows_the_error_and_keeps_the_computer() {
        let app = XCUIApplication()
        app.launchArguments = ["-RipcordFixture", "settings-paired", "-RipcordFixtureFail", "remove"]
        app.launch()
        app.buttons["settings-button"].tap()
        let row = app.buttons["paired-computer-sender-studio"]
        XCTAssertTrue(row.waitForExistence(timeout: 10))
        row.tap()
        app.buttons["remove-sender"].tap()
        let confirm = app.buttons["Remove studio mac"]
        XCTAssertTrue(confirm.waitForExistence(timeout: 5))
        confirm.tap()
        XCTAssertTrue(app.alerts["Something went wrong"].waitForExistence(timeout: 5), "no error was shown")
        app.alerts.buttons["OK"].tap()
        app.navigationBars.buttons.firstMatch.tap()
        XCTAssertTrue(app.buttons["paired-computer-sender-studio"].waitForExistence(timeout: 5), "the computer was removed")
    }
}
