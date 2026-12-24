import XCTest

final class InboxUITests: XCTestCase {
    override func setUp() {
        continueAfterFailure = false
    }

    @MainActor
    func test_unpaired_empty_inbox_leads_to_installing_and_pairing() {
        let app = launchFixture("empty-unpaired")
        let title = app.staticTexts["inbox-empty-title"]
        XCTAssertTrue(title.waitForExistence(timeout: 10))
        XCTAssertEqual(title.label, "No requests yet")
        XCTAssertTrue(app.staticTexts["inbox-empty-body"].label.hasPrefix("Pair this iPhone"))
        app.buttons["pair-button"].tap()
        assertInstallComesFirst(app)
    }

    @MainActor
    func test_empty_inbox_on_a_paired_iphone_does_not_ask_to_pair() {
        // The `empty` fixture has a paired computer and no requests yet.
        let app = launchFixture("empty")
        let title = app.staticTexts["inbox-empty-title"]
        XCTAssertTrue(title.waitForExistence(timeout: 10))
        XCTAssertEqual(title.label, "No requests right now")
        let body = app.staticTexts["inbox-empty-body"].label
        XCTAssertTrue(body.contains("appear here"), "body was \(body)")
        XCTAssertFalse(body.contains("Pair"), "body was \(body)")
        XCTAssertFalse(app.buttons["pair-button"].exists)
        // Another computer can still be paired from the toolbar.
        XCTAssertTrue(app.buttons["pair-toolbar-button"].isEnabled)
    }

    @MainActor
    func test_notifications_off_shows_the_fix() {
        let app = launchFixture("notifications-off")
        let banner = app.descendants(matching: .any)["notifications-off-banner"]
        XCTAssertTrue(banner.waitForExistence(timeout: 10))
        XCTAssertTrue(app.buttons["Turn on"].exists)
        // The notice leaves the inbox's large title on screen: it has a height, sits above the notice and lies inside
        // the window.
        let title = app.navigationBars.staticTexts["Ripcord"]
        XCTAssertTrue(title.exists, "the inbox's title is missing")
        XCTAssertGreaterThan(title.frame.height, 0, "the inbox's title has no height")
        XCTAssertLessThanOrEqual(title.frame.maxY, banner.frame.minY, "the inbox's title sits under the notice")
        XCTAssertTrue(app.windows.firstMatch.frame.contains(title.frame), "the inbox's title is outside the window")
    }

    @MainActor
    func test_long_inbox_scrolls_to_the_oldest_day() {
        let app = launchFixture("inbox-many")
        let list = app.descendants(matching: .any)["inbox-list"]
        XCTAssertTrue(list.waitForExistence(timeout: 10))
        let oldest = app.descendants(matching: .any).matching(identifier: "inbox-group-last").firstMatch
        var swipes = 0
        while !oldest.exists && swipes < 80 {
            // A hard fling: at `.fast` the way down takes almost two minutes. Much faster than this, and iOS takes it for no
            // scroll at all.
            app.swipeUp(velocity: 5_000)
            swipes += 1
        }
        XCTAssertTrue(oldest.exists, "the oldest day's header never appeared")
        app.swipeUp()
        let rows = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'inbox-row-'"))
        XCTAssertTrue(rows.element(boundBy: rows.count - 1).isHittable)
    }

    @MainActor
    func test_blocked_row_shows_no_card_content() {
        let app = launchFixture("inbox-mixed")
        XCTAssertTrue(app.descendants(matching: .any)["inbox-list"].waitForExistence(timeout: 10))
        let blocked = app.buttons.matching(NSPredicate(format: "label CONTAINS 'Ripcord blocked an unverified request'"))
        var swipes = 0
        while blocked.count == 0 && swipes < 10 {
            app.swipeUp()
            swipes += 1
        }
        let row = blocked.firstMatch
        XCTAssertTrue(row.exists)
        for text in ["Delete branch", "Deploy relay", "Backup finished", "Unknown sender"] {
            XCTAssertFalse(row.label.contains(text), "a blocked row must carry no card or sender content: \(text)")
        }
        // Why, in plain words: the stored reason code stays behind the request's Details.
        XCTAssertTrue(row.label.contains("Signature did not check out"), "row was \(row.label)")
        XCTAssertFalse(row.label.contains("bad_signature"), "row was \(row.label)")
    }
}
