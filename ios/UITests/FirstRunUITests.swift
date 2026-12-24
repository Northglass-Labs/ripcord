import XCTest

final class FirstRunUITests: XCTestCase {
    override func setUp() {
        continueAfterFailure = false
    }

    @MainActor
    func test_skipping_lands_on_the_empty_inbox() {
        let app = launchFixture("first-run")
        app.buttons["first-run-continue"].tap()
        app.buttons["first-run-not-now"].tap()
        app.buttons["first-run-later"].tap()
        XCTAssertTrue(app.staticTexts["inbox-empty-title"].waitForExistence(timeout: 10))
    }

    @MainActor
    func test_pairing_says_how_to_install_the_tool_first() {
        let app = launchFixture("first-run")
        app.buttons["first-run-continue"].tap()
        app.buttons["first-run-not-now"].tap()
        assertInstallComesFirst(app)
    }

    @MainActor
    func test_scan_opens_the_scanner_at_once() {
        let app = launchFixture("first-run")
        app.buttons["first-run-continue"].tap()
        app.buttons["first-run-not-now"].tap()
        app.buttons["first-run-scan"].tap()
        // The simulator has no camera, so the scanner says so and leads to the other way to pair.
        let paste = app.buttons["scanner-paste-instead"]
        XCTAssertTrue(paste.waitForExistence(timeout: 10), "a second page asks to scan")
        paste.tap()
        XCTAssertTrue(app.buttons["pair-paste-button"].waitForExistence(timeout: 5))
        XCTAssertFalse(paste.exists)
    }
}
