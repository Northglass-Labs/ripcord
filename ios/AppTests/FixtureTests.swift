#if DEBUG
import Foundation
import RipcordCore
import RipcordKit
import Testing

@testable import Ripcord

@Test func scenarios_parse_from_launch_arguments() {
    #expect(FixtureScenario.from(arguments: ["app", "-RipcordFixture", "inbox-mixed"]) == .inboxMixed)
    #expect(FixtureScenario.from(arguments: ["app", "-RipcordFixture", "nonsense"]) == nil)
    #expect(FixtureScenario.from(arguments: ["app"]) == nil)
}

@Test func a_launch_argument_turns_notifications_off_for_any_scenario() {
    #expect(FixtureScenario.forcesNotificationsOff(arguments: ["app", "-RipcordFixtureNotifications", "off"]))
    #expect(!FixtureScenario.forcesNotificationsOff(arguments: ["app", "-RipcordFixtureNotifications", "on"]))
    #expect(!FixtureScenario.forcesNotificationsOff(arguments: ["app", "-RipcordFixtureNotifications"]))
    #expect(!FixtureScenario.forcesNotificationsOff(arguments: ["app"]))
}

@Test func a_launch_argument_sets_the_fixture_biometry() {
    #expect(FixtureScenario.biometry(arguments: ["app", "-RipcordFixtureBiometry", "faceID"]) == .faceID)
    #expect(FixtureScenario.biometry(arguments: ["app", "-RipcordFixtureBiometry", "none"]) == BiometryKind.none)
    #expect(FixtureScenario.biometry(arguments: ["app", "-RipcordFixtureBiometry", "retina"]) == nil)
    #expect(FixtureScenario.biometry(arguments: ["app"]) == nil)
}

/// The store screenshots: a simulator has no enrolled Face ID, so without the argument a critical card names both.
@MainActor @Test func the_fixture_biometry_names_the_approve_button() throws {
    let arguments = ["app", "-RipcordFixture", "request-critical", "-RipcordFixtureBiometry", "faceID"]
    let model = AppModel(fixture: .requestCritical, arguments: arguments)
    let store = try #require(model.fixtureStore)
    let critical = try #require(store.items.first { $0.card?.auth == .biometric })
    #expect(model.makeRequestViewModel(critical).approveTitle == "Approve with Face ID")
}

@Test func a_launch_argument_sets_the_fixture_clock() {
    let time = FixtureClock.time(arguments: ["app", "-RipcordFixtureClock", "09:41"])
    #expect(time?.hour == 9 && time?.minute == 41)
    for bad in ["9:41", "24:00", "09:60", "0941", "09:4a", "09:41:00", ""] {
        #expect(FixtureClock.time(arguments: ["app", "-RipcordFixtureClock", bad]) == nil, "\(bad)")
    }
    #expect(FixtureClock.time(arguments: ["app"]) == nil)
}

@Test func the_fixture_zone_shows_the_asked_time() throws {
    // 22:20:00, 08:41:37, 14:00:00 and 03:50:00 GMT.
    let cases: [(TimeInterval, String)] = [
        (1_796_250_000, "GMT+1121"), (1_796_200_897, "GMT+0100"), (1_796_220_000, "GMT-0419"), (1_796_183_400, "GMT+0551"),
    ]
    for (seconds, expected) in cases {
        let date = Date(timeIntervalSince1970: seconds)
        let zone = FixtureClock.zone(showing: 9, 41, at: date)
        #expect(zone == expected)
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try #require(TimeZone(identifier: zone))
        #expect(calendar.component(.hour, from: date) == 9, "\(zone)")
        #expect(calendar.component(.minute, from: date) == 41, "\(zone)")
    }
}

@Test func mixed_inbox_has_every_state() {
    let states = Set(Fixtures.items(for: .inboxMixed, now: 1_800_000_000).map(\.record.state))
    #expect(states.isSuperset(of: [.pending, .approved, .denied, .expired, .withdrawn, .answeredElsewhere, .notice, .blocked]))
}

@Test func blocked_fixture_carries_no_card() {
    let blocked = Fixtures.items(for: .inboxMixed, now: 1_800_000_000).filter { $0.record.state == .blocked }
    #expect(!blocked.isEmpty && blocked.allSatisfy { $0.card == nil && $0.record.cardBytes == nil })
}

@Test func many_inbox_is_sixty_waiting_and_two_hundred_past() {
    let items = Fixtures.items(for: .inboxMany, now: 1_800_000_000)
    #expect(items.filter { $0.record.state == .pending }.count == 60)
    #expect(items.filter { $0.record.state != .pending }.count == 200)
}

@MainActor @Test func fixture_answer_flips_the_record() async {
    let store = FixtureStore(scenario: .requestWarning, now: { 1_800_000_000 })
    let item = store.items.first { $0.record.state == .pending }!
    #expect(await store.answer(item, action: "approve") == .sent)
    #expect(store.items.first { $0.id == item.id }?.record.state == .approved)
}

@Test func every_scenario_builds_and_its_opened_item_exists() {
    for scenario in FixtureScenario.allCases {
        let items = Fixtures.items(for: scenario, now: 1_800_000_000)
        // `request-missing` opens an id the inbox does not hold; every other scenario opens one it does.
        if let id = Fixtures.openedItemID(for: scenario) {
            #expect(items.contains { $0.id == id } == (scenario != .requestMissing), "\(scenario.rawValue)")
        }
        #expect(FixtureScenario(rawValue: scenario.rawValue) == scenario)
    }
    #expect(FixtureScenario.allCases.count == 21)
    #expect(Fixtures.state(for: .firstRun).hubs.isEmpty)
    // `empty-unpaired`: no hubs, no senders, no requests (first run is complete: see `AppModel.showsFirstRun`).
    #expect(FixtureScenario(rawValue: "empty-unpaired") == .emptyUnpaired)
    #expect(Fixtures.state(for: .emptyUnpaired).hubs.isEmpty)
    #expect(Fixtures.state(for: .emptyUnpaired).senders.isEmpty)
    #expect(Fixtures.items(for: .emptyUnpaired, now: 1_800_000_000).isEmpty)
    #expect(Fixtures.state(for: .empty).hubs.count == 1)
}

@Test func long_request_fills_the_card_limits() throws {
    let item = try #require(Fixtures.items(for: .requestLong, now: 1_800_000_000).first {
        $0.id == Fixtures.openedItemID(for: .requestLong)
    })
    let card = try #require(item.card)
    #expect(card.title.count == 140)
    #expect(card.body?.count == 600)
    #expect(card.fields.contains { $0.v.count == 300 && !$0.v.contains(" ") })
}

@Test func the_command_request_ends_in_its_command() throws {
    let item = try #require(Fixtures.items(for: .requestCommand, now: 1_800_000_000).first {
        $0.id == Fixtures.openedItemID(for: .requestCommand)
    })
    let pieces = RequestBody.pieces(in: try #require(item.card?.body))
    #expect(pieces.count == 2)
    #expect(pieces.last == .command(#"cd ~/code/web-app && ./deploy.sh --env production --message "New checkout page""#))
}

@Test func expiring_request_expires_four_seconds_after_launch() throws {
    let item = try #require(Fixtures.items(for: .requestExpiring, now: 1_800_000_000).first {
        $0.id == Fixtures.openedItemID(for: .requestExpiring)
    })
    #expect(item.record.expiresAt == 1_800_000_004)
}

@Test func the_gallery_can_widen_the_expiring_window() throws {
    // `-RipcordExpiringSeconds 45`: a slow large-text launch cannot outrun the expiry, and 45 s is still the last minute.
    let item = try #require(Fixtures.items(for: .requestExpiring, now: 1_800_000_000, expiringSeconds: 45).first {
        $0.id == Fixtures.openedItemID(for: .requestExpiring)
    })
    #expect(item.record.expiresAt == 1_800_000_045)
    #expect(Countdown.isUrgent(remaining: 45))
}

@Test func fixture_items_are_named_like_the_inbox_names_them() {
    for scenario in FixtureScenario.allCases {
        #expect(Fixtures.items(for: scenario, now: 1_800_000_000).allSatisfy { $0.id == $0.record.itemID })
    }
}

@Test func the_blocked_fixture_stores_a_reason_code_as_the_phone_does() {
    let blocked = Fixtures.items(for: .inboxMixed, now: 1_800_000_000).filter { $0.record.state == .blocked }
    #expect(blocked.map(\.record.blockedReason) == ["bad_signature"])
}

@MainActor @Test func a_card_that_no_longer_reads_can_be_staged() throws {
    let store = FixtureStore(scenario: .requestWarning, now: { 1_800_000_000 }, unreadableCard: true)
    let opened = try #require(store.items.first { $0.id == Fixtures.openedItemID(for: .requestWarning) })
    #expect(opened.card == nil && opened.record.state == .pending)
    #expect(store.items.filter { $0.card == nil }.count == 2)  // the opened request and the blocked one
}

@MainActor @Test func answering_after_expiry_says_expired() async {
    let item = FixtureStore(scenario: .requestWarning, now: { 1_800_000_000 }).items.first { $0.record.state == .pending }!
    let late = FixtureStore(scenario: .requestWarning, now: { 1_800_000_000 + 10_000 })
    #expect(await late.answer(item, action: "approve") == .expired)
}

@MainActor @Test func clear_history_keeps_waiting_requests() {
    let store = FixtureStore(scenario: .inboxMixed, now: { 1_800_000_000 })
    store.clearHistory()
    #expect(store.items.allSatisfy { $0.record.state == .pending })
    #expect(store.items.count == 2)
}

@MainActor @Test func removing_a_sender_withdraws_its_open_requests() throws {
    let store = FixtureStore(scenario: .inboxMixed, now: { 1_800_000_000 })
    let sender = store.state.senders.first { $0.name == "CI runner" }!
    try store.remove(sender)
    #expect(!store.state.senders.contains(sender))
    let open = store.items.filter { $0.record.senderID == sender.senderID && $0.record.state == .pending }
    #expect(open.isEmpty)
}

@MainActor @Test func leaving_a_hub_drops_its_senders() {
    let store = FixtureStore(scenario: .settingsPaired, now: { 1_800_000_000 })
    store.leave(store.state.hubs[0])
    #expect(store.state.hubs.isEmpty && store.state.senders.isEmpty)
}

/// Every sender name, hub address and card title, body and field the fixtures show.
private func allFixtureTexts() -> [(scenario: String, text: String)] {
    var all: [(scenario: String, text: String)] = []
    for scenario in FixtureScenario.allCases {
        let state = Fixtures.state(for: scenario)
        var texts = state.senders.map(\.name) + state.hubs.map(\.hub)
        for item in Fixtures.items(for: scenario, now: 1_800_000_000) {
            guard let card = item.card else { continue }
            texts += [card.title, card.body ?? ""] + card.fields.flatMap { [$0.k, $0.v] }
        }
        all += texts.map { (scenario.rawValue, $0) }
    }
    return all
}

@Test func fixtures_name_no_third_party_products() {
    let banned = ["Claude", "Codex", "ChatGPT", "OpenAI", "Anthropic", "Copilot", "Cursor", "Gemini"]
    for (scenario, text) in allFixtureTexts() {
        for word in banned {
            #expect(!text.localizedCaseInsensitiveContains(word), "\(scenario): \"\(text)\" names \(word)")
        }
    }
}

@Test func fixtures_name_no_real_repository_or_path() {
    for (scenario, text) in allFixtureTexts() {
        for needle in ["/Users/", "Northglass-Labs/"] {
            #expect(!text.contains(needle), "\(scenario): \"\(text)\" contains \(needle)")
        }
    }
}

@MainActor @Test func pair_scenarios_open_the_pair_sheet_in_their_phase() {
    #expect(Fixtures.pairPhase(for: .pairStart) == .entering)
    #expect(Fixtures.pairPhase(for: .pairCode) == .showingCode("536990"))
    #expect(Fixtures.pairPhase(for: .pairPaired) == .paired("studio mac"))
    #expect(Fixtures.pairPhase(for: .inboxMixed) == nil)
}
#endif
