import XCTest

extension XCTestCase {
    /// Taps Allow on the notification permission alert if it is on screen now.
    @MainActor
    func allowNotificationsIfShown() {
        let allow = XCUIApplication(bundleIdentifier: "com.apple.springboard").alerts.buttons["Allow"]
        if allow.exists { allow.tap() }
    }

    /// A fresh install asks for notification permission at the first pairing, not at launch; taps Allow when the alert shows up.
    @MainActor
    func allowNotificationsIfAsked(timeout: TimeInterval = 15) {
        let allow = XCUIApplication(bundleIdentifier: "com.apple.springboard").alerts.buttons["Allow"]
        if allow.waitForExistence(timeout: timeout) { allow.tap() }
    }
}

extension XCTestCase {
    /// Taps the notification banner at the top of the screen as soon as one shows.
    @MainActor
    func tapNotificationBanner(timeout: TimeInterval) {
        let banner = XCUIApplication(bundleIdentifier: "com.apple.springboard").descendants(matching: .any)
            .matching(NSPredicate(format: "identifier == %@", "NotificationShortLookView")).firstMatch
        XCTAssertTrue(banner.waitForExistence(timeout: timeout), "no notification appeared")
        banner.tap()
    }

    /// Waits until the banner titled `title` is gone, opens Notification Center and taps the notification there: the way a
    /// request is reached that nobody saw arrive. There a tap shows an Open button first, and it only spreads a pile when
    /// the app has several.
    @MainActor
    func tapInNotificationCenter(_ app: XCUIApplication, titled title: String, timeout: TimeInterval) {
        let springboard = XCUIApplication(bundleIdentifier: "com.apple.springboard")
        let banner = springboard.descendants(matching: .any)
            .matching(NSPredicate(format: "identifier == %@", "NotificationShortLookView")).firstMatch
        XCTAssertTrue(banner.waitForExistence(timeout: timeout), "no notification appeared")
        let gone = XCTNSPredicateExpectation(predicate: NSPredicate(format: "exists == false"), object: banner)
        XCTAssertEqual(XCTWaiter().wait(for: [gone], timeout: 20), .completed, "the banner stayed")
        springboard.coordinate(withNormalizedOffset: CGVector(dx: 0.3, dy: 0.001))
            .press(forDuration: 0.05, thenDragTo: springboard.coordinate(withNormalizedOffset: CGVector(dx: 0.3, dy: 0.8)))
        let entry = springboard.descendants(matching: .any)
            .matching(NSPredicate(format: "label CONTAINS %@", title)).firstMatch
        XCTAssertTrue(entry.waitForExistence(timeout: 5), "Notification Center does not list it: \(springboard.debugDescription)")
        let open = springboard.buttons["Open"]
        for _ in 0..<4 where app.state != .runningForeground {
            // What iOS counts as seen lies below the screen until it is pulled up.
            if entry.exists, !entry.isHittable { springboard.swipeUp() }
            if entry.exists { entry.tap() }
            // At once: the button is gone again after a few seconds.
            if open.exists || open.waitForExistence(timeout: 1) { open.tap() }
            _ = app.wait(for: .runningForeground, timeout: 3)
        }
    }

    /// The system finishes opening an app a moment after it comes to the front, and that is when a wrong answer to the
    /// tap stops it. So being in front is not enough: the app has to be running still a few seconds later.
    @MainActor
    func assertOpensAndStaysOpen(_ app: XCUIApplication) {
        XCTAssertTrue(app.wait(for: .runningForeground, timeout: 10), "the tap did not open Ripcord")
        XCTAssertFalse(app.wait(for: .notRunning, timeout: 4), "Ripcord stopped after the tap")
        XCTAssertEqual(app.state, .runningForeground)
    }
}

extension XCTestCase {
    /// Taps the pencil at the end of a name's row, just past the field itself, and types `name` over what is there.
    @MainActor
    func typeOverName(_ app: XCUIApplication, field id: String, with name: String) {
        let field = app.textFields[id]
        field.coordinate(withNormalizedOffset: CGVector(dx: 1, dy: 0.5)).withOffset(CGVector(dx: 14, dy: 0)).tap()
        XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 5), "the pencil does not start typing")
        let clear = app.buttons["Clear the name"]
        XCTAssertTrue(clear.waitForExistence(timeout: 3), "the old name has to be deleted letter by letter")
        clear.tap()
        app.typeText(name)
    }
}

extension XCTestCase {
    /// A person may well have the app before the tool, so wherever the app says to run `ripcord setup`, how to install the
    /// tool comes first, and both are in view without scrolling.
    @MainActor
    func assertInstallComesFirst(_ app: XCUIApplication) {
        let install = app.buttons["Copy command brew install northglass-labs/tap/ripcord"]
        let setup = app.buttons["Copy command ripcord setup"]
        XCTAssertTrue(install.waitForExistence(timeout: 10), "nothing says how to install the tool")
        XCTAssertTrue(setup.exists)
        XCTAssertLessThan(install.frame.maxY, setup.frame.minY)
        XCTAssertTrue(install.isHittable && setup.isHittable)
        XCTAssertTrue(app.buttons["install-share"].isHittable, "the link cannot be sent to the computer")
        XCTAssertFalse(app.staticTexts["Copied"].exists)
        // Anywhere on the command, not only on its symbol.
        install.coordinate(withNormalizedOffset: CGVector(dx: 0.2, dy: 0.5)).tap()
        XCTAssertTrue(app.staticTexts["Copied"].waitForExistence(timeout: 3))
    }
}

// MARK: Fixture scenarios (Debug builds only; see ios/App/Fixtures)

/// Launches the app in a fixture scenario, in light or dark mode and at the default or the largest accessibility
/// text size. The appearance is an argument that wins over the one chosen in Settings, so no test depends on what an
/// earlier one chose; nil leaves it out.
@MainActor
func launchFixture(
    _ scenario: String, appearance: String? = "light", largeText: Bool = false, extraArguments: [String] = []
) -> XCUIApplication {
    let app = XCUIApplication()
    var arguments = ["-RipcordFixture", scenario]
    if let appearance { arguments += ["-RipcordAppearance", appearance] }
    if largeText {
        arguments += ["-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXXXL"]
    }
    app.launchArguments = arguments + extraArguments
    app.launch()
    return app
}

/// Whether the screen is dark, by its average brightness.
@MainActor
func isDark(_ app: XCUIApplication) -> Bool {
    var average: UInt8 = 0
    let one = CGContext(
        data: &average, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 1, space: CGColorSpaceCreateDeviceGray(),
        bitmapInfo: CGImageAlphaInfo.none.rawValue)
    one?.interpolationQuality = .high
    if let screen = app.screenshot().image.cgImage { one?.draw(screen, in: CGRect(x: 0, y: 0, width: 1, height: 1)) }
    return average < 128
}

/// Keeps a screenshot named `name`, then runs Apple's accessibility audit (which reports clipped text and low
/// contrast). In that order, so a screen that fails the audit can still be looked at.
///
/// One finding is no defect: the contrast of page text that is not wholly in view, because it runs on under a bar or past
/// the end of the page. The audit then measures the pixels of whatever covers it.
@MainActor
func auditAndCapture(_ app: XCUIApplication, _ name: String) throws {
    let attachment = XCTAttachment(screenshot: app.screenshot())
    attachment.name = name
    attachment.lifetime = .keepAlways
    XCTContext.runActivity(named: name) { $0.add(attachment) }
    let pages = [app.scrollViews.firstMatch, app.collectionViews.firstMatch].filter(\.exists)
    let pageEnd = pages.first?.frame.maxY ?? .infinity
    // The last bar: with a sheet open, the first is that of the screen behind it, which can end lower.
    let topBarEnd = app.navigationBars.allElementsBoundByIndex.last?.frame.maxY ?? -.infinity
    // Contrast on its own: together with the others, some of its findings name no element.
    for types in [XCUIAccessibilityAuditType.all.subtracting(.contrast), .contrast] {
        try app.performAccessibilityAudit(for: types) { issue in
            var isCovered = false
            if issue.auditType == .contrast, let element = issue.element,
                element.frame.maxY > pageEnd || element.frame.minY < topBarEnd
            {
                let same = NSPredicate(format: "label == %@", element.label)
                isCovered = pages.contains { $0.descendants(matching: .any).matching(same).firstMatch.exists }
            }
            // The failure itself names no element; this line in the log does.
            let element = issue.element.map { "\($0.elementType.rawValue) '\($0.label)' \($0.frame)" } ?? "no element"
            let verdict = isCovered ? "COVERED" : "AUDIT"
            print("\(verdict) \(name): \(issue.compactDescription) | \(element) | \(issue.detailedDescription)")
            return isCovered
        }
    }
}

/// Scrolls down in small steps until nothing covers `element`.
@MainActor
func scroll(_ app: XCUIApplication, to element: XCUIElement) {
    for _ in 0..<20 where !element.isHittable { app.swipeUp(velocity: .slow) }
}

/// Opens a scenario in light, dark and the largest text, waits for `ready`, audits and captures each as
/// `<name>-light`, `-dark` and `-large` (`name` defaults to the scenario's).
@MainActor
func checkVariants(_ scenario: String, name: String? = nil, extraArguments: [String] = [], ready: (XCUIApplication) -> XCUIElement) throws {
    let name = name ?? scenario
    for (suffix, appearance, large) in [("light", "light", false), ("dark", "dark", false), ("large", "light", true)] {
        let app = launchFixture(scenario, appearance: appearance, largeText: large, extraArguments: extraArguments)
        XCTAssertTrue(ready(app).waitForExistence(timeout: 10), "\(name)-\(suffix): the screen did not appear")
        try auditAndCapture(app, "\(name)-\(suffix)")
        app.terminate()
    }
}

extension XCTestCase {
    /// A fresh real launch shows the first run: Continue, then `allow` (or Not now), then Later. The app keeps that
    /// it was finished, so a launch after an earlier test has none: `required` (a fresh install) insists on it.
    @MainActor
    func passFirstRun(_ app: XCUIApplication, allow: Bool = false, finish: Bool = true, required: Bool = false) {
        let next = app.buttons["first-run-continue"]
        let appeared = next.waitForExistence(timeout: required ? 15 : 6)
        if required { XCTAssertTrue(appeared, "the first run did not appear") }
        guard appeared else { return }
        next.tap()
        let ask = app.buttons[allow ? "first-run-allow" : "first-run-not-now"]
        XCTAssertTrue(ask.waitForExistence(timeout: 10))
        ask.tap()
        if allow { allowNotificationsIfAsked(timeout: 10) }
        if finish {
            let later = app.buttons["first-run-later"]
            XCTAssertTrue(later.waitForExistence(timeout: 10))
            later.tap()
        }
    }
}
