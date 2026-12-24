import XCTest

final class PairUITests: XCTestCase {
    override func setUp() {
        continueAfterFailure = false
    }

    @MainActor
    func test_code_reads_in_two_groups() {
        let app = launchFixture("pair-code")
        let code = app.staticTexts["pair-code"]
        XCTAssertTrue(code.waitForExistence(timeout: 10))
        XCTAssertEqual(code.label, "536 990")
    }

    @MainActor
    func test_pairing_says_how_to_install_the_tool_first() {
        assertInstallComesFirst(launchFixture("pair-start"))
    }

    /// The computer shows this name from the first pairing on, so the row says that it can be changed here.
    @MainActor
    func test_the_name_row_starts_typing_at_its_pencil() {
        let app = launchFixture("pair-start")
        XCTAssertTrue(app.textFields["pair-device-name"].waitForExistence(timeout: 10))
        typeOverName(app, field: "pair-device-name", with: "Blue phone")
        XCTAssertEqual(app.textFields["pair-device-name"].value as? String, "Blue phone")
    }

    @MainActor
    func test_paired_offers_a_command_to_try_and_done() {
        let app = launchFixture("pair-paired")
        XCTAssertTrue(app.staticTexts["pair-paired"].waitForExistence(timeout: 10))
        XCTAssertEqual(app.staticTexts["pair-paired"].label, "Paired with studio mac")
        XCTAssertTrue(app.buttons["Copy command ripcord notify \"Hello from Ripcord\""].exists)
        XCTAssertTrue(app.buttons["pair-done"].exists)
    }

    @MainActor
    func test_scanner_without_a_camera_offers_paste_and_close() throws {
        let app = launchFixture("pair-start")
        app.buttons["pair-scan-button"].tap()
        XCTAssertTrue(app.staticTexts["scanner-unavailable-title"].waitForExistence(timeout: 10))
        XCTAssertTrue(app.buttons["scanner-paste-instead"].exists)
        XCTAssertTrue(app.buttons["scanner-close"].exists)
        try auditAndCapture(app, "scanner-no-camera")
        app.buttons["scanner-paste-instead"].tap()
        XCTAssertTrue(app.buttons["pair-paste-button"].waitForExistence(timeout: 5))
    }
}
