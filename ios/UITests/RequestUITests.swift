import XCTest

final class RequestUITests: XCTestCase {
    override func setUp() {
        continueAfterFailure = false
    }

    @MainActor private func any(_ app: XCUIApplication, _ id: String) -> XCUIElement { app.descendants(matching: .any)[id] }

    @MainActor
    func test_approve_shows_the_outcome() {
        let app = launchFixture("request-warning")
        let approve = app.buttons["request-approve"]
        XCTAssertTrue(approve.waitForExistence(timeout: 10))
        approve.tap()
        let state = any(app, "request-state")
        XCTAssertTrue(state.waitForExistence(timeout: 5))
        XCTAssertTrue(state.label.contains("Approved"), "state was \(state.label)")
        XCTAssertFalse(app.buttons["request-approve"].exists)
    }

    @MainActor
    func test_an_answer_looks_sent_only_once_the_hub_has_it() {
        let app = launchFixture("request-warning", extraArguments: ["-RipcordAnswerSeconds", "8"])
        XCTAssertTrue(app.buttons["request-approve"].waitForExistence(timeout: 10))
        app.buttons["request-approve"].tap()
        let sending = any(app, "request-sending"), state = any(app, "request-state")
        XCTAssertTrue(sending.waitForExistence(timeout: 2), "the tap shows nothing")
        XCTAssertTrue(sending.label.contains("Sending your answer: Approve"), "it says \(sending.label)")
        XCTAssertFalse(state.exists)
        XCTAssertFalse(app.buttons["request-approve"].exists && app.buttons["request-approve"].isEnabled, "a second answer is possible")
        // Slow: it says that the answer is not out yet, and that it is kept.
        let late = NSPredicate(format: "label CONTAINS 'Still sending: Approve' AND label CONTAINS 'kept on this iPhone'")
        wait(for: [expectation(for: late, evaluatedWith: sending)], timeout: 6)
        XCTAssertFalse(state.exists)
        XCTAssertTrue(state.waitForExistence(timeout: 10), "the receipt never came")
        XCTAssertTrue(state.label.hasPrefix("Approved at "), "it says \(state.label)")
        XCTAssertTrue(any(app, "request-receipt").label.contains("The hub has your signed answer."))
        XCTAssertFalse(sending.exists)
    }

    @MainActor
    func test_a_failed_answer_says_why_and_can_be_given_again() {
        let app = launchFixture("request-warning", extraArguments: ["-RipcordFixtureFail", "answer"])
        let deny = app.buttons["request-deny"]
        XCTAssertTrue(deny.waitForExistence(timeout: 10))
        deny.tap()
        let outcome = any(app, "request-outcome")
        XCTAssertTrue(outcome.waitForExistence(timeout: 5))
        XCTAssertEqual(outcome.label, "Nothing was sent. The request is still open; you can try again.")
        XCTAssertFalse(any(app, "request-state").exists)
        XCTAssertTrue(deny.waitForExistence(timeout: 2) && deny.isEnabled && app.buttons["request-approve"].isEnabled)
    }

    /// The signed answer is kept, so there is nothing left to decide: the other button must not come back.
    @MainActor
    func test_an_answer_the_hub_refused_is_kept_and_sent_again() {
        let app = launchFixture("request-warning", extraArguments: ["-RipcordFixtureFail", "hub"])
        XCTAssertTrue(app.buttons["request-approve"].waitForExistence(timeout: 10))
        app.buttons["request-approve"].tap()
        let tryNow = app.buttons["request-try-now"]
        XCTAssertTrue(tryNow.waitForExistence(timeout: 5))
        let waiting = any(app, "request-sending").label
        XCTAssertTrue(waiting.contains("Not confirmed yet: Approve") && waiting.contains("kept on this iPhone"), "it says \(waiting)")
        XCTAssertFalse(app.buttons["request-approve"].exists || app.buttons["request-deny"].exists, "a second answer is possible")
        XCTAssertFalse(any(app, "request-state").exists)
        tryNow.tap()
        let state = any(app, "request-state")
        XCTAssertTrue(state.waitForExistence(timeout: 5))
        XCTAssertTrue(state.label.hasPrefix("Approved at "), "it says \(state.label)")
    }

    @MainActor
    func test_one_tap_copies_a_field_or_a_detail() {
        let app = launchFixture("request-critical")
        let command = any(app, "request-field-0")
        XCTAssertTrue(command.waitForExistence(timeout: 10))
        XCTAssertTrue(command.label.contains("git push origin --delete fix/x"))
        XCTAssertFalse(any(app, "copied").exists)
        command.tap()
        XCTAssertTrue(any(app, "copied").waitForExistence(timeout: 2), "nothing says it is copied")
        app.buttons["Details"].firstMatch.tap()
        let id = app.buttons.matching(NSPredicate(format: "label CONTAINS 'Request ID'")).firstMatch
        XCTAssertTrue(id.waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["request-approve"].isHittable, "copying must not answer")
    }

    /// A command is a block of its own, so one tap takes along the command and nothing else.
    @MainActor
    func test_one_tap_copies_the_command_a_request_is_about() {
        let app = launchFixture("request-command")
        let command = app.buttons["request-command-0"]
        XCTAssertTrue(command.waitForExistence(timeout: 10))
        XCTAssertEqual(command.label, #"Copy command cd ~/code/web-app && ./deploy.sh --env production --message "New checkout page""#)
        // Its two paragraphs are one text for VoiceOver, and one to copy.
        let words = app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH 'Why: '")).firstMatch
        XCTAssertTrue(words.isHittable)
        XCTAssertTrue(words.label.hasSuffix("\nReplaces the version that is live now."), "it says \(words.label)")
        command.tap()
        XCTAssertTrue(any(app, "copied").waitForExistence(timeout: 2), "nothing says it is copied")
        XCTAssertTrue(app.buttons["request-approve"].isHittable, "copying must not answer")
    }

    @MainActor
    func test_the_next_request_is_one_tap_away_after_an_answer() {
        let app = launchFixture("request-critical")
        XCTAssertTrue(app.buttons["request-approve"].waitForExistence(timeout: 10))
        XCTAssertFalse(app.buttons["request-next"].exists, "it must not hurry anyone past the open request")
        app.buttons["request-deny"].tap()
        let next = app.buttons["request-next"]
        XCTAssertTrue(next.waitForExistence(timeout: 5))
        XCTAssertTrue(next.label.contains("Deploy relay to dev"), "it says \(next.label)")
        next.tap()
        XCTAssertTrue(app.buttons["request-approve"].waitForExistence(timeout: 5))
        XCTAssertTrue(any(app, "request-header").label.contains("Deploy relay to dev"))
        // Back leads to the inbox, not to the request that was just answered.
        app.navigationBars.buttons.firstMatch.tap()
        XCTAssertTrue(any(app, "inbox-list").waitForExistence(timeout: 5))
    }

    /// The page must not push the bar together: the name of the next request then runs out of its box.
    @MainActor
    func test_the_next_request_has_room_for_its_name_in_the_largest_text() {
        let app = launchFixture("request-critical", largeText: true)
        XCTAssertTrue(app.buttons["request-deny"].waitForExistence(timeout: 10))
        app.buttons["request-deny"].tap()
        let next = app.buttons["request-next"]
        XCTAssertTrue(next.waitForExistence(timeout: 5))
        let largest = UITraitCollection(preferredContentSizeCategory: .accessibilityExtraExtraExtraLarge)
        let line = UIFont.preferredFont(forTextStyle: .subheadline, compatibleWith: largest).lineHeight
        XCTAssertGreaterThanOrEqual(next.frame.height, 2 * line + 24 - 1, "two lines and 12 points above and below them")
    }

    @MainActor
    func test_deny_shows_the_outcome() {
        let app = launchFixture("request-warning")
        let deny = app.buttons["request-deny"]
        XCTAssertTrue(deny.waitForExistence(timeout: 10))
        deny.tap()
        let state = any(app, "request-state")
        XCTAssertTrue(state.waitForExistence(timeout: 5))
        XCTAssertTrue(state.label.contains("Denied"), "state was \(state.label)")
    }

    @MainActor
    func test_long_request_keeps_the_decision_bar_in_reach() {
        for large in [false, true] {
            let app = launchFixture("request-long", largeText: large)
            let approve = app.buttons["request-approve"], deny = app.buttons["request-deny"]
            XCTAssertTrue(approve.waitForExistence(timeout: 10), "large=\(large)")
            XCTAssertTrue(approve.isHittable, "approve not hittable, large=\(large)")
            XCTAssertTrue(deny.isHittable, "deny not hittable, large=\(large)")
            app.terminate()
        }
    }

    @MainActor
    func test_request_that_expires_on_screen_disables_the_decision() {
        let app = launchFixture("request-expiring")
        XCTAssertTrue(app.buttons["request-approve"].waitForExistence(timeout: 10))
        let state = any(app, "request-state")
        XCTAssertTrue(state.waitForExistence(timeout: 12), "no outcome line after expiry")
        XCTAssertTrue(state.label.contains("Expired"), "state was \(state.label)")
        let approve = app.buttons["request-approve"]
        XCTAssertTrue(!approve.exists || !approve.isEnabled)
    }

    @MainActor
    func test_blocked_request_shows_no_card_content() {
        let app = launchFixture("request-blocked")
        XCTAssertTrue(any(app, "request-blocked").waitForExistence(timeout: 10))
        XCTAssertFalse(app.buttons["request-approve"].exists)
        XCTAssertFalse(app.buttons["request-deny"].exists)
        XCTAssertTrue(app.staticTexts["Ripcord blocked an unverified request"].exists)
        // None of the other fixture requests' content (titles, field keys, field values) is on this screen.
        let wouldBe = [
            "Delete branch", "Deploy relay", "Restart the build", "Install a package", "Rotate the", "Backup finished",
            "Agent", "build agent", "Command", "web-app", "Environment", "Host", "build-01", "Path", "Package", "left-pad", "Branch", "Step",
        ]
        for text in wouldBe {
            let hit = app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS %@", text)).firstMatch
            XCTAssertFalse(hit.exists, "blocked screen shows \(text)")
        }
        // And nothing to copy: a copy would carry text nobody verified.
        XCTAssertFalse(app.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH 'request-field-'")).firstMatch.exists)
        // The stored reason code is behind Details.
        let reason = app.staticTexts["bad_signature"]
        XCTAssertFalse(reason.exists)
        app.buttons["Details"].firstMatch.tap()
        XCTAssertTrue(reason.waitForExistence(timeout: 5))
    }

    @MainActor
    func test_a_request_whose_card_no_longer_reads_says_so() throws {
        // Not blocked, but its stored card does not parse (as after a stricter parser in an update): never a blank page.
        let app = launchFixture("request-warning", extraArguments: ["-RipcordFixtureFail", "card"])
        XCTAssertTrue(any(app, "request-unreadable").waitForExistence(timeout: 10), "a blank page")
        XCTAssertTrue(app.staticTexts["Ripcord cannot show this request"].exists)
        XCTAssertFalse(app.buttons["request-approve"].exists)
        XCTAssertFalse(app.buttons["request-deny"].exists)
        try app.performAccessibilityAudit()
    }

    @MainActor
    func test_outcome_stays_visible_after_a_decision_on_a_scrolled_card() {
        let app = launchFixture("request-long")
        let approve = app.buttons["request-approve"]
        XCTAssertTrue(approve.waitForExistence(timeout: 10))
        for _ in 0..<4 { app.swipeUp(velocity: .fast) }
        approve.tap()
        let state = any(app, "request-state")
        XCTAssertTrue(state.waitForExistence(timeout: 5))
        XCTAssertTrue(state.isHittable, "the outcome is not on screen without scrolling")
        XCTAssertTrue(state.label.contains("Approved"), "state was \(state.label)")
    }

    @MainActor
    func test_large_text_stacks_approve_above_deny() {
        let app = launchFixture("request-warning", largeText: true)
        let approve = app.buttons["request-approve"], deny = app.buttons["request-deny"]
        XCTAssertTrue(approve.waitForExistence(timeout: 10))
        XCTAssertLessThan(approve.frame.minY, deny.frame.minY)
    }
}
