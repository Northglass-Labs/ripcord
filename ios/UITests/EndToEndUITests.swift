import XCTest

/// The phone's side of the simulator run. It needs the computer's side (`SimulatorDriverE2ETests`), so only
/// `scripts/ios-test.sh e2e` runs it; the `ui` scope skips it.
final class EndToEndUITests: XCTestCase {
    private let wait: TimeInterval = 90

    override func setUp() {
        continueAfterFailure = false
    }

    @MainActor
    func test_pair_approve_deny_notice() throws {
        let app = XCUIApplication()
        app.launch()

        // The first run: welcome, allow notifications, then pair from its pairing sheet with the invite the driver
        // put on the pasteboard.
        passFirstRun(app, allow: true, finish: false, required: true)
        let scan = app.buttons["first-run-scan"]
        XCTAssertTrue(scan.waitForExistence(timeout: 30))
        scan.tap()
        // The simulator has no camera to scan with.
        let pasteInstead = app.buttons["scanner-paste-instead"]
        XCTAssertTrue(pasteInstead.waitForExistence(timeout: 10))
        pasteInstead.tap()
        // The system keeps Paste disabled until the pasteboard holds a string, and the pasteboard can still hold an
        // earlier string while the driver has not yet put the invite there: a paste that fails is tried again.
        let code = app.staticTexts["pair-code"]
        let deadline = Date().addingTimeInterval(wait)
        while !code.exists && Date() < deadline {
            let paste = app.buttons["pair-paste-button"]
            if paste.exists && paste.isEnabled { paste.tap() }
            // The permission alert can appear at launch or when pairing asks for it.
            if waitUntil(6, { allowNotificationsIfShown(); return code.exists }) { break }
            let retry = app.buttons["pair-retry"]
            if retry.exists { retry.tap() }
        }
        XCTAssertTrue(code.exists, "no pairing code")
        // Two groups of three digits.
        let digits = code.label
        XCTAssertNotNil(digits.range(of: #"^\d{3} \d{3}$"#, options: .regularExpression), "code format: \(digits)")
        let paired = app.staticTexts["pair-paired"]
        XCTAssertTrue(paired.waitForExistence(timeout: wait), "never paired")
        XCTAssertEqual(paired.label, "Paired with studio mac")
        app.buttons["pair-done"].tap()

        try answer(app, title: "e2e approve", button: "request-approve", outcome: "Approved")
        // The second one is opened from Notification Center while it waits, with the app closed. The simulator does not
        // run the notification extension for a simulated push, so the notification has the general text, not the title.
        XCUIDevice.shared.press(.home)
        app.terminate()
        tapInNotificationCenter(app, titled: "Ripcord: new request", timeout: 60)
        assertOpensAndStaysOpen(app)
        try answerOpened(app, title: "e2e deny", button: "request-deny", outcome: "Denied")

        // The notice arrives without an answer; all three are in the history.
        let notice = row(app, title: "e2e notice")
        XCTAssertTrue(appears(app, notice), "the notice never arrived")
        XCTAssertTrue(row(app, title: "e2e approve").exists)
        XCTAssertTrue(row(app, title: "e2e deny").exists)
        XCTAssertTrue(app.descendants(matching: .any)["inbox-group-last"].exists, "the history is grouped by day")

        let shot = XCTAttachment(screenshot: app.screenshot())
        shot.name = "inbox-after-run"
        shot.lifetime = .keepAlways
        add(shot)

        // A notification for the request that was approved first, tapped on the home screen, opens that request, although
        // another one is open in the app.
        row(app, title: "e2e deny").tap()
        XCTAssertTrue(app.staticTexts["e2e deny"].waitForExistence(timeout: 10))
        XCUIDevice.shared.press(.home)
        tapNotificationBanner(timeout: 60)
        assertOpensAndStaysOpen(app)
        XCTAssertTrue(app.staticTexts["e2e approve"].waitForExistence(timeout: 10), "another screen opened")
        let state = app.descendants(matching: .any)["request-state"]
        XCTAssertTrue(state.waitForExistence(timeout: 10))
        XCTAssertTrue(state.label.contains("Approved"), "state is \(state.label)")
    }

    @MainActor private func row(_ app: XCUIApplication, title: String) -> XCUIElement {
        app.buttons.containing(NSPredicate(format: "label CONTAINS %@", title)).firstMatch
    }

    /// Waits for the row, pulling to refresh while it is missing (the local relay has no push, so the inbox also
    /// polls).
    @MainActor private func appears(_ app: XCUIApplication, _ element: XCUIElement) -> Bool {
        waitUntil(wait) {
            if element.exists { return true }
            let list = app.collectionViews["inbox-list"].exists ? app.collectionViews["inbox-list"] : app.otherElements["inbox-list"]
            if list.exists {
                list.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.2))
                    .press(forDuration: 0.1, thenDragTo: list.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.7)))
            }
            return element.waitForExistence(timeout: 3)
        }
    }

    @MainActor private func answer(_ app: XCUIApplication, title: String, button: String, outcome: String) throws {
        let item = row(app, title: title)
        XCTAssertTrue(appears(app, item), "\(title) never arrived")
        item.tap()
        try answerOpened(app, title: title, button: button, outcome: outcome)
    }

    /// Answers the request that is open in the app, waits for its outcome and goes back to the inbox.
    @MainActor private func answerOpened(_ app: XCUIApplication, title: String, button: String, outcome: String) throws {
        XCTAssertTrue(app.staticTexts[title].waitForExistence(timeout: 10), "\(title) is not on screen")
        let tap = app.buttons[button]
        XCTAssertTrue(tap.waitForExistence(timeout: 10), "no \(button)")
        tap.tap()
        let state = app.descendants(matching: .any)["request-state"]
        XCTAssertTrue(state.waitForExistence(timeout: wait), "\(title): no outcome")
        XCTAssertTrue(waitUntil(wait) { state.label.contains(outcome) }, "\(title): state is \(state.label), not \(outcome)")
        app.navigationBars.buttons.element(boundBy: 0).tap()
        XCTAssertTrue(app.buttons["settings-button"].waitForExistence(timeout: 10))
    }

    @MainActor private func waitUntil(_ timeout: TimeInterval, _ condition: () -> Bool) -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if condition() { return true }
            Thread.sleep(forTimeInterval: 0.5)
        }
        return condition()
    }
}
