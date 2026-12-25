import XCTest

/// At the largest text most pages are longer than the screen, and the accessibility audit only judges what is in view.
/// These tests check the rest: each page scrolls to its last control, and the bar at the bottom keeps its words whole.
/// The smallest iPhone is where this breaks first, so `scripts/ios-gallery.sh` runs this class there as well.
final class LargestTextUITests: XCTestCase {
    override func setUp() {
        continueAfterFailure = false
    }

    @MainActor
    private func any(_ app: XCUIApplication, _ id: String) -> XCUIElement {
        app.descendants(matching: .any).matching(identifier: id).firstMatch
    }

    /// Scrolls until `id` can be tapped, and gives it back.
    @MainActor @discardableResult
    private func reach(_ app: XCUIApplication, _ id: String, line: UInt = #line) -> XCUIElement {
        let element = any(app, id)
        XCTAssertTrue(element.waitForExistence(timeout: 10), "\(id) is not on the page", line: line)
        scroll(app, to: element)
        XCTAssertTrue(element.isHittable, "\(id) cannot be reached", line: line)
        return element
    }

    @MainActor
    func test_the_first_run() {
        let app = launchFixture("first-run", largeText: true)
        reach(app, "first-run-continue").tap()
        reach(app, "first-run-allow")
        reach(app, "first-run-not-now").tap()
        for id in ["first-run-scan", "first-run-sample", "first-run-later"] { reach(app, id) }
    }

    @MainActor
    func test_the_empty_inbox() {
        let unpaired = launchFixture("empty-unpaired", largeText: true)
        for id in ["pair-button", "sample-request-button", "security-explainer-link"] { reach(unpaired, id) }
        unpaired.terminate()
        let paired = launchFixture("empty", largeText: true)
        for id in ["sample-request-button", "security-explainer-link"] { reach(paired, id) }
    }

    @MainActor
    func test_pairing() {
        for (scenario, ids) in [
            ("pair-start", ["pair-scan-button", "pair-paste-button", "pair-device-name"]),
            ("pair-paired", ["pair-done"]),
            ("pair-failed", ["pair-retry"]),
        ] {
            let app = launchFixture(scenario, largeText: true)
            for id in ids { reach(app, id) }
            app.terminate()
        }
        let app = launchFixture("pair-start", largeText: true, extraArguments: ["-RipcordScannerAccess", "denied"])
        reach(app, "pair-scan-button").tap()
        for id in ["scanner-open-settings", "scanner-paste-instead"] { reach(app, id) }
    }

    @MainActor
    func test_settings() {
        let app = launchFixture("settings-paired", largeText: true)
        app.buttons["settings-button"].tap()
        let computer = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'paired-computer-'")).firstMatch
        XCTAssertTrue(computer.waitForExistence(timeout: 10))
        scroll(app, to: computer)
        computer.tap()
        reach(app, "remove-sender")
        app.navigationBars.buttons.firstMatch.tap()
        for id in ["leave-hub", "clear-history", "about-link"] { reach(app, id) }
    }

    /// The sample's bar is a copy of the real one's look, so its buttons must not be squashed either.
    @MainActor
    func test_the_samples_buttons() {
        let request = launchFixture("request-warning", largeText: true)
        let real = request.buttons["request-approve"]
        XCTAssertTrue(real.waitForExistence(timeout: 10))
        let height = real.frame.height
        request.terminate()

        let app = launchFixture("empty-unpaired", largeText: true)
        reach(app, "sample-request-button").tap()
        for id in ["sample-approve", "sample-deny"] {
            XCTAssertTrue(app.buttons[id].waitForExistence(timeout: 10))
            XCTAssertEqual(app.buttons[id].frame.height, height, accuracy: 1, "\(id) is not as tall as a real button")
        }
    }

    /// The sample's outcome is a whole sentence. It may need scrolling, but it pushes nothing off the screen.
    @MainActor
    func test_the_samples_outcome() {
        let app = launchFixture("empty-unpaired", largeText: true)
        reach(app, "sample-request-button").tap()
        let approve = reach(app, "sample-approve")
        let banner = any(app, "sample-banner")
        let bannerEnd = banner.frame.maxY
        approve.tap()
        let outcome = any(app, "sample-outcome")
        XCTAssertTrue(outcome.waitForExistence(timeout: 10))
        // Its lower edge: the frame's upper one belongs to its background, which runs on under the title.
        XCTAssertEqual(banner.frame.maxY, bannerEnd, accuracy: 1, "the outcome pushes the banner over the title")
        for _ in 0..<5 where outcome.frame.maxY > app.frame.maxY { outcome.swipeUp(velocity: .slow) }
        XCTAssertLessThanOrEqual(outcome.frame.maxY, app.frame.maxY, "the end of the outcome cannot be reached")
    }
}
