import XCTest

/// Every fixture scenario launches and shows its screen. No audits here: each screen's own tests run them.
final class FixtureSmokeUITests: XCTestCase {
    private static let scenarios = [
        "first-run", "empty", "inbox-mixed", "inbox-many", "notifications-off", "request-warning",
        "request-critical", "request-notice", "request-approved", "request-blocked", "request-long", "request-command",
        "request-expiring", "request-cold", "request-missing", "pair-start", "pair-code", "pair-paired", "pair-failed",
        "settings-paired",
    ]

    /// What each kind of scenario lands on: the inbox, its empty or first-run state, a request (or the route's waiting
    /// or missing state) or the pairing sheet.
    private static let landing = [
        "first-run-continue", "inbox-list", "inbox-empty-title", "request-state", "request-approve", "pair-device-name", "pair-code",
        "pair-paired", "pair-error", "request-blocked", "request-header", "route-loading", "route-back-to-inbox",
    ]

    override func setUp() {
        continueAfterFailure = true
    }

    @MainActor
    func test_every_scenario_launches() {
        for scenario in Self.scenarios {
            let app = launchFixture(scenario)
            XCTAssertTrue(app.wait(for: .runningForeground, timeout: 10), "\(scenario): not running")
            let landed = app.descendants(matching: .any)
                .matching(NSPredicate(format: "identifier IN %@", Self.landing))
                .firstMatch
            XCTAssertTrue(landed.waitForExistence(timeout: 10), "\(scenario): no screen element")
            app.terminate()
        }
    }
}
