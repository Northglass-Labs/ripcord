import XCTest

/// The five App Store screenshots, in light mode, from the fixtures. `scripts/ios-store-screenshots.sh` runs this class
/// on two simulators and exports the `store-*` attachments. No audit here: the gallery does that.
final class StoreScreenshotUITests: XCTestCase {
    override func setUp() {
        continueAfterFailure = false
    }

    @MainActor private func any(_ app: XCUIApplication, _ id: String) -> XCUIElement { app.descendants(matching: .any)[id] }

    /// The app's clock agrees with the 9:41 status bar, and a biometric card says what an iPhone with Face ID says (the
    /// simulator has none enrolled).
    private let storeArguments = ["-RipcordFixtureClock", "09:41", "-RipcordFixtureBiometry", "faceID"]

    /// Waits for the screen's ready element, runs `check`, then keeps the whole screen (status bar included) as `name`.
    @MainActor
    private func capture(
        _ scenario: String, as name: String, ready: (XCUIApplication) -> XCUIElement,
        check: (XCUIApplication) -> Void = { _ in }
    ) {
        let app = launchFixture(scenario, extraArguments: storeArguments)
        XCTAssertTrue(ready(app).waitForExistence(timeout: 10), "\(name): the screen did not appear")
        check(app)
        let attachment = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
        app.terminate()
    }

    @MainActor
    func test_store_screenshots() {
        capture("inbox-mixed", as: "store-1-inbox-mixed") { self.any($0, "inbox-list") } check: { app in
            // Answered ten minutes before the 9:41 the status bar shows.
            let row = app.descendants(matching: .any)
                .matching(NSPredicate(format: "label CONTAINS %@", "Restart the build server")).firstMatch
            XCTAssertTrue(row.label.contains("9:31"), "the inbox's times follow the run's clock: \(row.label)")
        }
        capture("request-critical", as: "store-2-request-critical") { $0.buttons["request-approve"] } check: { app in
            XCTAssertEqual(app.buttons["request-approve"].label, "Approve with Face ID")
            XCTAssertTrue(app.staticTexts["Either answer needs Face ID"].exists)
        }
        capture("request-approved", as: "store-3-request-approved") { self.any($0, "request-state") }
        capture("pair-code", as: "store-4-pair-code") { $0.staticTexts["pair-code"] }
        capture("empty", as: "store-5-security-explainer") { app in
            let link = self.any(app, "security-explainer-link")
            if link.waitForExistence(timeout: 10) { link.tap() }
            return self.any(app, "security-explainer")
        }
    }
}
