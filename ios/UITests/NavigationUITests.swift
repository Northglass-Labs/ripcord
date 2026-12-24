import XCTest

final class NavigationUITests: XCTestCase {
    override func setUp() {
        continueAfterFailure = false
    }

    @MainActor
    func test_empty_inbox_explains_pairing() {
        let app = XCUIApplication()
        app.launch()
        passFirstRun(app)
        XCTAssertTrue(app.staticTexts["inbox-empty-title"].waitForExistence(timeout: 10))
        XCTAssertTrue(app.staticTexts["inbox-empty-body"].label.hasPrefix("Pair this iPhone"))
        let pair = app.buttons["pair-button"]
        XCTAssertTrue(pair.exists)
        pair.tap()
        XCTAssertTrue(app.navigationBars["Pair a computer"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["pair-paste-button"].exists)
        XCTAssertTrue(app.buttons["pair-scan-button"].exists)
        app.buttons["pair-cancel"].tap()
        XCTAssertTrue(app.staticTexts["inbox-empty-title"].waitForExistence(timeout: 5))
    }

    @MainActor
    func test_about_carries_the_endorsement() {
        let app = XCUIApplication()
        app.launch()
        passFirstRun(app)
        let settings = app.buttons["settings-button"]
        XCTAssertTrue(settings.waitForExistence(timeout: 10))
        settings.tap()
        let about = app.buttons["about-link"]
        XCTAssertTrue(about.waitForExistence(timeout: 5))
        about.tap()
        XCTAssertTrue(app.staticTexts["a Northglass Product"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.descendants(matching: .any)["about-licence"].exists)
        XCTAssertTrue(app.descendants(matching: .any)["about-third-party-components"].exists)
    }
}
