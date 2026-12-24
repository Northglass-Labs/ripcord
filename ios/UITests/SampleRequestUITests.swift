import XCTest

/// ADR-009: the labelled sample request, from both entry points. It signs and sends nothing.
final class SampleRequestUITests: XCTestCase {
    override func setUp() {
        continueAfterFailure = false
    }

    private func element(_ app: XCUIApplication, _ id: String) -> XCUIElement {
        app.descendants(matching: .any).matching(identifier: id).firstMatch
    }

    @MainActor
    func test_empty_inbox_opens_the_sample() {
        let app = launchFixture("empty-unpaired")
        let entry = app.buttons["sample-request-button"]
        XCTAssertTrue(entry.waitForExistence(timeout: 10))
        entry.tap()

        let banner = element(app, "sample-banner")
        XCTAssertTrue(banner.waitForExistence(timeout: 10))
        XCTAssertEqual(banner.label, "Sample. Not signed, not sent.")
        XCTAssertTrue(element(app, "sample-badge").exists)
        XCTAssertTrue(element(app, "sample-unsigned-line").exists)
        XCTAssertFalse(element(app, "request-verified").exists)
        XCTAssertFalse(element(app, "request-countdown").exists)
        // VoiceOver says "sample" on the buttons too, with hints off.
        XCTAssertEqual(app.buttons["sample-approve"].label, "Approve sample")
        XCTAssertEqual(app.buttons["sample-deny"].label, "Deny sample")

        app.buttons["sample-approve"].tap()
        let outcome = element(app, "sample-outcome")
        XCTAssertTrue(outcome.waitForExistence(timeout: 10))
        XCTAssertTrue(outcome.label.contains("You approved the sample. Nothing was sent."))
        XCTAssertFalse(app.buttons["sample-approve"].exists)
        XCTAssertFalse(app.buttons["sample-deny"].exists)

        app.buttons["sample-close"].tap()
        XCTAssertTrue(app.staticTexts["inbox-empty-title"].waitForExistence(timeout: 10))
        XCTAssertEqual(app.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH 'inbox-row-'")).count, 0)
    }

    /// The paired copy of the empty inbox offers the sample too.
    @MainActor
    func test_paired_empty_inbox_offers_the_sample() {
        let app = launchFixture("empty")
        XCTAssertTrue(app.buttons["sample-request-button"].waitForExistence(timeout: 10))
        XCTAssertFalse(app.buttons["pair-button"].exists)
    }

    @MainActor
    func test_first_run_opens_the_sample() {
        let app = launchFixture("first-run")
        app.buttons["first-run-continue"].tap()
        app.buttons["first-run-not-now"].tap()
        let entry = app.buttons["first-run-sample"]
        XCTAssertTrue(entry.waitForExistence(timeout: 10))
        entry.tap()

        let deny = app.buttons["sample-deny"]
        XCTAssertTrue(deny.waitForExistence(timeout: 10))
        deny.tap()
        let outcome = element(app, "sample-outcome")
        XCTAssertTrue(outcome.waitForExistence(timeout: 10))
        XCTAssertTrue(outcome.label.contains("You denied the sample. Nothing was sent."))

        app.buttons["sample-close"].tap()
        XCTAssertTrue(app.buttons["first-run-scan"].waitForExistence(timeout: 10))
    }

    /// A fresh install with notifications off, at the largest text, still reaches the sample and answers it.
    @MainActor
    func test_sample_on_a_fresh_install_at_the_largest_text() {
        let app = launchFixture("empty-unpaired", largeText: true, extraArguments: ["-RipcordFixtureNotifications", "off"])
        let entry = app.buttons["sample-request-button"]
        XCTAssertTrue(entry.waitForExistence(timeout: 10))
        var swipes = 0
        while !entry.isHittable && swipes < 2 {
            app.swipeUp()
            swipes += 1
        }
        XCTAssertTrue(entry.isHittable, "the sample button needs more than two swipes")
        entry.tap()

        let approve = app.buttons["sample-approve"]
        XCTAssertTrue(approve.waitForExistence(timeout: 10))
        XCTAssertTrue(approve.isHittable)
        approve.tap()
        XCTAssertTrue(element(app, "sample-outcome").waitForExistence(timeout: 10))
    }
}
