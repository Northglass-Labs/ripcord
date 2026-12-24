import XCTest

final class LaunchUITests: XCTestCase {
    @MainActor
    func testTheShellShowsTheProductName() {
        let app = XCUIApplication()
        app.launch()
        passFirstRun(app)
        XCTAssertTrue(app.staticTexts["Ripcord"].waitForExistence(timeout: 10))
    }
}
