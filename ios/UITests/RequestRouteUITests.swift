import XCTest

/// A tapped notification must land on its request: a wait with a visible state, then the request, or a plain
/// statement that it is gone. Never a blank page.
final class RequestRouteUITests: XCTestCase {
    override func setUp() {
        continueAfterFailure = false
    }

    @MainActor private func any(_ app: XCUIApplication, _ id: String) -> XCUIElement { app.descendants(matching: .any)[id] }

    @MainActor
    func test_cold_route_shows_the_request_not_a_blank_page() {
        // The route points at the critical request; nothing is loaded and the inbox's first load takes 1.5 s.
        let app = launchFixture("request-cold")
        let loading = any(app, "route-loading")
        let header = any(app, "request-header")
        // Within a second the waiting state, or already the request, is on screen: never neither.
        let deadline = Date().addingTimeInterval(1)
        var shown = false
        repeat { shown = loading.exists || header.exists } while !shown && Date() < deadline
        XCTAssertTrue(shown, "a blank page: neither the waiting state nor the request is on screen")
        XCTAssertTrue(header.waitForExistence(timeout: 6), "the request never appeared")
        let approve = app.buttons["request-approve"]
        XCTAssertTrue(approve.waitForExistence(timeout: 2))
        XCTAssertTrue(approve.isHittable)
    }

    @MainActor
    func test_cold_route_shows_a_stored_request_without_waiting_for_the_hubs() {
        // The notification service extension already stored the request; the hubs take a minute to answer.
        let app = launchFixture("request-cold", extraArguments: ["-RipcordColdDelayMs", "60000", "-RipcordColdStored", "YES"])
        XCTAssertTrue(any(app, "request-header").waitForExistence(timeout: 5), "the stored request waited for the hubs")
        XCTAssertTrue(app.buttons["request-approve"].isHittable)
    }

    @MainActor
    func test_a_request_that_is_opened_takes_the_place_of_the_one_on_screen() {
        // As when a notification is tapped while another request is open.
        let app = launchFixture("request-warning", extraArguments: ["-RipcordOpenAfter", "3"])
        let first = app.staticTexts["Deploy relay to dev"]
        XCTAssertTrue(first.waitForExistence(timeout: 5))
        let second = app.staticTexts["Delete branch fix/x on web-app"]
        XCTAssertTrue(second.waitForExistence(timeout: 10), "the first request stayed on screen")
        XCTAssertFalse(first.exists)
        // Back leads to the inbox, not to the first request.
        app.navigationBars.buttons.element(boundBy: 0).tap()
        XCTAssertTrue(any(app, "inbox-list").waitForExistence(timeout: 5))
    }

    @MainActor
    func test_missing_route_says_so() {
        let app = launchFixture("request-missing")
        XCTAssertTrue(app.staticTexts["This request is no longer here"].waitForExistence(timeout: 8))
        let back = app.buttons["route-back-to-inbox"]
        XCTAssertTrue(back.waitForExistence(timeout: 2))
        back.tap()
        XCTAssertTrue(any(app, "inbox-list").waitForExistence(timeout: 5))
        XCTAssertFalse(back.exists)
    }
}
