import Foundation
import RipcordCore
import RipcordKit
import Testing

@testable import Ripcord

private let t0: UInt64 = 1_795_581_172

private func card(
    title: String = "Deploy the site", auth: CardAuth = .unlock, severity: Severity = .info, kind: CardKind = .approval,
    createdAt: UInt64 = t0, expiresAt: UInt64 = t0 + 300
) -> Card {
    Card(
        kind: kind, requestID: "r", title: title, body: "Body", fields: [CardField(k: "Host", v: "studio-mac")],
        severity: severity,
        actions: kind == .approval
            ? [
                CardAction(id: "approve", label: "Approve", style: "primary"),
                CardAction(id: "deny", label: "Deny", style: "danger"),
            ] : [],
        auth: auth, source: nil, createdAt: createdAt, expiresAt: expiresAt)
}

private func item(
    _ id: String, state: CardState, receivedAt: UInt64, expiresAt: UInt64 = t0 + 300, card: Card? = card(),
    reason: String? = nil
) -> InboxItem {
    let record = CardRecord(
        hub: "https://hub.example.com", inboxID: "inbox", senderID: "sender", requestID: id, cardBytes: nil,
        state: state, pendingAnswer: nil, receivedAt: receivedAt, expiresAt: expiresAt, blockedReason: reason)
    return InboxItem(id: "hub/inbox/\(id)", record: record, card: card, senderName: "studio mac")
}

@MainActor @Suite struct InboxViewModelTests {
    @Test func inbox_orders_pending_first() async {
        let loaded = [
            item("old-approved", state: .approved, receivedAt: t0 + 5),
            item("new-denied", state: .denied, receivedAt: t0 + 50),
            item("old-pending", state: .pending, receivedAt: t0 + 1),
            item("answering", state: .answering, receivedAt: t0 + 2),
            item("new-pending", state: .pending, receivedAt: t0 + 40),
            item("blocked", state: .blocked, receivedAt: t0 + 60, card: nil, reason: "signature"),
        ]
        let model = InboxViewModel(load: { loaded })
        await model.refresh()
        #expect(model.pending.map(\.record.requestID) == ["new-pending", "old-pending", "answering"])
        #expect(model.history.map(\.record.requestID) == ["blocked", "new-denied", "old-approved"])
        #expect(model.items.count == 6)
    }

    @Test func what_runs_out_first_is_on_top_and_answers_on_their_way_come_last() {
        let model = InboxViewModel(
            load: { [] },
            items: [
                item("answering", state: .answering, receivedAt: t0 + 50, expiresAt: t0 + 20),
                item("late", state: .pending, receivedAt: t0 + 40, expiresAt: t0 + 900),
                item("same-newer", state: .pending, receivedAt: t0 + 30),
                item("same-older", state: .pending, receivedAt: t0 + 2),
                item("soon", state: .pending, receivedAt: t0 + 1, expiresAt: t0 + 60),
            ])
        #expect(model.pending.map(\.record.requestID) == ["soon", "same-newer", "same-older", "late", "answering"])
    }

    @Test func the_next_request_is_the_most_urgent_one_that_still_needs_a_person() {
        let answered = item("answered", state: .approved, receivedAt: t0 + 60)
        let open = [
            item("answering", state: .answering, receivedAt: t0 + 50, expiresAt: t0 + 60),
            item("unreadable", state: .pending, receivedAt: t0 + 45, expiresAt: t0 + 70, card: nil),
            item("soon", state: .pending, receivedAt: t0 + 1, expiresAt: t0 + 90),
            item("late", state: .pending, receivedAt: t0 + 40, expiresAt: t0 + 900),
        ]
        let model = InboxViewModel(load: { [] }, items: [answered] + open)
        #expect(model.next(after: answered.id, now: t0 + 30)?.record.requestID == "soon")
        #expect(model.next(after: open[2].id, now: t0 + 30)?.record.requestID == "late", "never the one on screen")
        #expect(model.next(after: answered.id, now: t0 + 100)?.record.requestID == "late", "one that ran out needs nobody")
        #expect(model.next(after: answered.id, now: t0 + 1_000) == nil)
    }

    @Test func polling_refreshes_until_it_is_cancelled() async {
        let loads = Counter()
        let sleeps = Counter()
        let model = InboxViewModel(
            load: {
                await loads.bump()
                return []
            },
            pollInterval: 10,
            sleep: { seconds in
                #expect(seconds == 10)
                if await sleeps.bump() >= 3 { throw CancellationError() }
            })
        await model.poll()
        #expect(await loads.value == 3)
    }

    @Test func refreshes_asked_for_during_a_refresh_run_once_more_after_it() async {
        let loads = Counter()
        let model = InboxViewModel(load: {
            let n = await loads.bump()
            try? await Task.sleep(for: .milliseconds(100))
            return [item("load-\(n)", state: .pending, receivedAt: t0)]
        })
        let first = Task { await model.refresh() }
        while await loads.value == 0 { await Task.yield() }
        // Two more arrive while the first load runs: they share one more pass, never a third. (A call that arrives
        // before a pass has started loading is served by that pass.)
        async let second: Void = model.refresh()
        async let third: Void = model.refresh()
        _ = await (first.value, second, third)
        #expect(await loads.value == 2)
        #expect(model.items.map(\.record.requestID) == ["load-2"])
    }

    @Test func a_refresh_asked_for_during_a_refresh_returns_after_the_pass_that_follows() async {
        let loads = Counter()
        let model = InboxViewModel(load: {
            let n = await loads.bump()
            try? await Task.sleep(for: .milliseconds(100))
            return [item("load-\(n)", state: .pending, receivedAt: t0)]
        })
        let running = Task { await model.refresh() }
        while await loads.value == 0 { await Task.yield() }
        // An answer made on screen asks for a refresh while the route's own refresh still runs: the count it
        // reports must come from a load that started after the answer.
        await model.refresh()
        #expect(model.items.map(\.record.requestID) == ["load-2"])
        #expect(!model.isRefreshing)
        await running.value
    }

    @Test func a_stored_request_shows_before_the_network_answers() async {
        let tapped = item("tapped", state: .pending, receivedAt: t0)
        let loads = Counter()
        let model = InboxViewModel(
            load: {
                await loads.bump()
                try? await Task.sleep(for: .milliseconds(300))
                return [tapped, item("from-hub", state: .pending, receivedAt: t0 + 1)]
            },
            loadStored: { [tapped] })
        // A cold launch from a tapped notification: the first refresh waits on the hubs.
        let refreshing = Task { await model.refresh() }
        while await loads.value == 0 { await Task.yield() }
        await model.showStored()
        #expect(model.items.map(\.id) == [tapped.id])
        #expect(model.isRefreshing)
        // The route resolves from the stored copy at once, without waiting for the hubs.
        let shown = RouteResolution.resolve(
            id: tapped.id, items: model.items, hasLoaded: model.hasLoaded, isRefreshing: model.isRefreshing,
            refreshedSinceRoute: false)
        #expect(shown == .found(tapped.id))
        // An empty archive is no proof the hubs have nothing: only a refresh ends the first load.
        #expect(!model.hasLoaded)
        await refreshing.value
        #expect(model.items.map(\.record.requestID) == ["from-hub", "tapped"])
        #expect(model.hasLoaded)
    }

    /// Opening the app must not wait for the network: the phone already holds every request it was shown before.
    @Test func the_inbox_opens_with_what_the_phone_stored() async {
        let stored = item("stored", state: .pending, receivedAt: t0)
        let asked = Counter()
        let model = InboxViewModel(
            load: {
                await asked.bump()
                try? await Task.sleep(for: .seconds(30))
                return []
            },
            loadStored: { [stored] })
        let polling = Task { await model.poll() }
        // The hubs have been asked and have not answered.
        while await asked.value == 0 { await Task.yield() }
        #expect(model.items.map(\.id) == [stored.id])
        polling.cancel()
    }

    @Test func a_stored_read_never_replaces_what_a_finished_refresh_showed() async {
        let started = Counter()
        let model = InboxViewModel(
            load: { [item("from-hub", state: .pending, receivedAt: t0)] },
            loadStored: {
                await started.bump()
                try? await Task.sleep(for: .milliseconds(200))
                return [item("stale", state: .pending, receivedAt: t0)]
            })
        let stored = Task { await model.showStored() }
        while await started.value == 0 { await Task.yield() }
        await model.refresh()
        await stored.value
        #expect(model.items.map(\.record.requestID) == ["from-hub"])
    }

    @Test func blocked_rows_show_only_the_blocked_text() {
        let blocked = item("b", state: .blocked, receivedAt: t0, card: nil, reason: "signature")
        let row = RowPresentation(blocked)
        #expect(row.title == "Ripcord blocked an unverified request")
        #expect(row.stateWord == "Blocked")
        #expect(row.severity == nil)
    }

    @Test func state_words_are_the_brief_words() {
        #expect(StateWord.word(.approved) == "Approved")
        #expect(StateWord.word(.denied) == "Denied")
        #expect(StateWord.word(.answeredElsewhere) == "Answered elsewhere")
        #expect(StateWord.word(.withdrawn) == "Withdrawn")
        #expect(StateWord.word(.expired) == "Expired")
        #expect(StateWord.word(.notice) == "Notice")
        #expect(StateWord.word(.blocked) == "Blocked")
    }

    @Test func the_hub_summary_states_what_it_sees_and_no_more() {
        let text = SettingsViewModel.hubSummary
        for fact in ["inbox IDs", "sender IDs", "request IDs", "sizes", "timing", "push token", "relay",
                     "whether you approved or denied", "names of this iPhone and your computers", "cannot read a card", "forge an answer", "keys stay on this iPhone"] {
            #expect(text.localizedCaseInsensitiveContains(fact), "\(fact)")
        }
        #expect(!text.localizedCaseInsensitiveContains("replay"))
        #expect(!text.localizedCaseInsensitiveContains("capabilities"))
    }

    @Test func severity_has_a_word_and_a_symbol() {
        for severity in [Severity.info, .warning, .critical] {
            let meaning = Meaning.severity(severity)
            #expect(!meaning.word.isEmpty)
            #expect(!meaning.symbol.isEmpty)
        }
        #expect(Set([Severity.info, .warning, .critical].map { Meaning.severity($0).word }).count == 3)
    }
}

@MainActor @Suite struct RequestViewModelTests {
    private func model(
        _ item: InboxItem, now: UInt64 = t0 + 10, outcome: AnswerOutcome = .sent
    ) -> RequestViewModel {
        RequestViewModel(item: item, now: { now }, answer: { _, _, _ in outcome }, biometry: .faceID)
    }

    @Test func biometric_title_follows_the_device() {
        let biometric = item("a", state: .pending, receivedAt: t0, card: card(auth: .biometric))
        let unlock = item("b", state: .pending, receivedAt: t0)
        func vm(_ item: InboxItem, _ kind: BiometryKind) -> RequestViewModel {
            RequestViewModel(item: item, now: { t0 + 10 }, answer: { _, _, _ in .sent }, biometry: kind)
        }
        #expect(vm(biometric, .faceID).approveTitle == "Approve with Face ID")
        #expect(vm(biometric, .touchID).approveTitle == "Approve with Touch ID")
        #expect(vm(biometric, .opticID).approveTitle == "Approve with Optic ID")
        #expect(vm(biometric, .none).approveTitle == "Approve with Face ID or Touch ID")
        #expect(vm(unlock, .faceID).approveTitle == "Approve")
        #expect(vm(biometric, .faceID).biometrySymbol == "faceid")
        #expect(vm(biometric, .touchID).biometrySymbol == "touchid")
        #expect(vm(biometric, .opticID).biometrySymbol == "opticid")
        #expect(vm(biometric, .none).biometrySymbol == nil)
        #expect(vm(unlock, .faceID).biometrySymbol == nil)
    }

    @Test func a_pending_answer_locks_the_decision() async {
        let fresh = model(item("a", state: .pending, receivedAt: t0))
        #expect(!fresh.isDecisionLocked)
        let vm = model(item("a", state: .pending, receivedAt: t0), outcome: .failed("pending_answer"))
        await vm.answer("approve")
        #expect(vm.isDecisionLocked, "it cannot be read, sent or replaced")
        let other = model(item("a", state: .pending, receivedAt: t0), outcome: .failed("signing"))
        await other.answer("approve")
        #expect(!other.isDecisionLocked && other.canAnswer(now: t0 + 10))
    }

    @Test func an_answer_in_flight_locks_the_decision() async {
        let gate = Counter()
        let vm = RequestViewModel(
            item: item("a", state: .pending, receivedAt: t0), now: { t0 + 10 },
            answer: { _, _, _ in
                await gate.bump()
                try? await Task.sleep(for: .milliseconds(100))
                return .sent
            })
        let task = Task { await vm.answer("approve") }
        while await gate.value == 0 { await Task.yield() }
        #expect(vm.isDecisionLocked)
        await task.value
        #expect(!vm.isDecisionLocked)
    }

    @Test func arrival_text_is_plain() {
        func text(_ delay: Int64) -> String {
            let sent = UInt64(Int64(t0) - delay)
            let c = card(createdAt: sent)
            return model(item("a", state: .pending, receivedAt: t0, card: c)).arrivalText
        }
        #expect(text(1) == "Arrived 1 second after it was sent")
        #expect(text(3) == "Arrived 3 seconds after it was sent")
        #expect(text(0) == "Arrived 0 seconds after it was sent")
        #expect(text(-2) == "Arrived before its send time (the clocks differ)")
    }

    @Test func countdown_reaches_expired() {
        let vm = model(item("a", state: .pending, receivedAt: t0))
        #expect(vm.countdownText(now: t0 + 298) == "0:02 left")
        #expect(vm.countdownText(now: t0 + 300) == "0:00 left")
        #expect(!vm.isExpired(now: t0 + 300))
        #expect(vm.countdownText(now: t0 + 301) == "Expired")
        #expect(vm.isExpired(now: t0 + 301))
        #expect(vm.countdownText(now: t0) == "5:00 left")
        #expect(Countdown.text(remaining: 3_725) == "1:02:05 left")
    }

    @Test func biometric_cards_label_face_id() {
        let biometric = model(item("a", state: .pending, receivedAt: t0, card: card(auth: .biometric)))
        #expect(biometric.approveTitle == "Approve with Face ID")
        #expect(biometric.denyTitle == "Deny")
        let unlock = model(item("a", state: .pending, receivedAt: t0, card: card(auth: .unlock)))
        #expect(unlock.approveTitle == "Approve")
    }

    @Test func the_arrival_delay_is_received_minus_created_in_whole_seconds() {
        let vm = model(item("a", state: .pending, receivedAt: t0 + 7, card: card(createdAt: t0 + 2)))
        #expect(vm.arrivalDelay == 5)
    }

    @Test func only_a_live_pending_approval_can_be_answered() {
        #expect(model(item("a", state: .pending, receivedAt: t0)).canAnswer(now: t0 + 10))
        #expect(!model(item("a", state: .pending, receivedAt: t0)).canAnswer(now: t0 + 301))
        #expect(!model(item("a", state: .approved, receivedAt: t0)).canAnswer(now: t0 + 10))
        #expect(!model(item("a", state: .notice, receivedAt: t0, card: card(kind: .notice))).canAnswer(now: t0 + 10))
        #expect(!model(item("a", state: .blocked, receivedAt: t0, card: nil)).canAnswer(now: t0 + 10))
    }

    @Test func answer_outcomes_read_the_way_the_brief_says() async {
        let cases: [(AnswerOutcome, String, CardState?, String?)] = [
            (.sent, "approve", .approved, nil),
            (.sent, "deny", .denied, nil),
            (.alreadyDecided, "approve", .answeredElsewhere, "Answered elsewhere"),
            (.cancelled, "approve", .withdrawn, "Withdrawn"),
            (.expired, "approve", .expired, "Expired"),
            (.failed("answer_pending"), "deny", .answering, "Still sending: Approve"),
            (.failed("cancelled"), "approve", .answering, "Still sending: Approve"),
            (.failed("unauthorized"), "approve", .answering, "Not confirmed yet: Approve"),
        ]
        for (outcome, action, state, message) in cases {
            let vm = model(item("a", state: .pending, receivedAt: t0), outcome: outcome)
            await vm.answer(action)
            #expect(vm.message == message, "\(outcome)")
            #expect(vm.state == (state ?? .pending), "\(outcome)")
            #expect(!vm.isAnswering)
        }
    }

    @Test func an_answer_that_signed_nothing_says_nothing_was_sent() async {
        for code in ["signing", "keys", "not_answerable", "unknown_request", "storage"] {
            let vm = model(item("a", state: .pending, receivedAt: t0), outcome: .failed(code))
            await vm.answer("approve")
            #expect(vm.message == "Nothing was sent. The request is still open; you can try again.", "\(code)")
            #expect(vm.state == .pending)
        }
        // After the card has expired there is no "still open".
        let late = model(item("a", state: .pending, receivedAt: t0), now: t0 + 400, outcome: .failed("signing"))
        await late.answer("approve")
        #expect(late.message == "Nothing was sent.")
    }

    /// iOS drops the key for critical answers when the face or finger it is bound to changes, and pairing again reuses the
    /// keys of a hub this phone knows.
    @Test func a_critical_answer_that_could_not_be_signed_says_what_a_changed_face_id_needs() async {
        let critical = item("a", state: .pending, receivedAt: t0, card: card(auth: .biometric))
        let vm = model(critical, outcome: .failed("signing"))
        #expect(vm.shortMessage == nil)
        await vm.answer("approve")
        #expect(vm.shortMessage == "Nothing was sent.", "the bar has no room for more at the largest text sizes")
        #expect(
            vm.message
                == "Nothing was sent. The request is still open; you can try again. If this keeps happening and you set up Face ID again since you paired, choose Leave this hub in Ripcord's Settings, then pair again."
        )
        let finger = RequestViewModel(
            item: critical, now: { t0 + 10 }, answer: { _, _, _ in .failed("signing") }, biometry: .touchID)
        await finger.answer("deny")
        #expect(finger.message?.contains("keeps happening and you added or removed a fingerprint since you paired") == true)
        let late = model(critical, now: t0 + 400, outcome: .failed("signing"))
        await late.answer("approve")
        #expect(late.message == "Nothing was sent.")
    }

    /// iOS asks once whether Ripcord may use Face ID. After a no every critical answer fails, and pairing again changes
    /// nothing about that.
    @Test func a_critical_answer_says_so_when_face_id_cannot_be_used() async {
        var usable = BiometryKind.faceID
        let vm = RequestViewModel(
            item: item("a", state: .pending, receivedAt: t0, card: card(auth: .biometric)), now: { t0 + 10 },
            answer: { _, _, _ in .failed("signing") }, biometry: usable)
        #expect(vm.signingLine == "Either answer needs Face ID")
        usable = .none
        await vm.answer("approve")
        #expect(
            vm.message
                == "Nothing was sent. The request is still open; you can try again. Face ID or Touch ID can't be used right now. Lock the iPhone, unlock it with the passcode and try again. If that doesn't help, check in the iPhone's Settings that it is set up and that Ripcord is allowed to use it."
        )
    }

    @Test func a_failed_push_registration_does_not_ask_for_permission() {
        let text = PairViewModel.message(for: PairingError.noRelayToken)
        #expect(text.contains("Apple") && text.contains("connection") && !text.contains("Allow"))
    }

    @Test func an_answer_that_expired_unsent_says_nothing_will_be_sent() async {
        let vm = model(item("a", state: .pending, receivedAt: t0), now: t0 + 400, outcome: .expiredUnsent)
        await vm.answer("approve")
        #expect(vm.state == .expired)
        #expect(
            vm.message == "The request expired before your answer could be confirmed. Nothing more will be sent.")
        #expect(!(vm.message ?? "").contains("kept"))
        #expect(!(vm.message ?? "").contains("reached"))
        #expect(!vm.canAnswer(now: t0 + 400))
    }

    @Test func a_huge_expiry_from_the_hub_does_not_trap() {
        var record = item("a", state: .pending, receivedAt: t0).record
        record.expiresAt = UInt64.max
        let vm = RequestViewModel(
            item: InboxItem(id: "a", record: record, card: card(), senderName: "s"), now: { t0 + 10 },
            answer: { _, _, _ in .sent })
        #expect(vm.canAnswer(now: t0 + 10))
        #expect(vm.countdownText(now: t0 + 10).hasSuffix("left"))
        #expect(secondsBetween(0, UInt64.max) == -Int64.max)
    }

    @Test func an_unreadable_stored_answer_does_not_invite_a_retry() async {
        let vm = model(item("a", state: .pending, receivedAt: t0), outcome: .failed("pending_answer"))
        await vm.answer("approve")
        let message = vm.message ?? ""
        #expect(message.contains("cannot be sent"))
        #expect(message.contains("new request"))
        #expect(!message.contains("try again"))
        #expect(!message.contains("kept"))
    }

    @Test func a_build_without_answering_says_nothing_was_sent() async throws {
        let empty = try emptyBundle()
        let app = AppModel(bundle: empty)
        #expect(app.answering == nil)
        let vm = app.makeRequestViewModel(item("a", state: .pending, receivedAt: t0))
        await vm.answer("approve")
        let message = vm.message ?? ""
        #expect(message.hasPrefix("Nothing was sent."))
        #expect(!message.contains("kept"))
    }

    @Test func a_second_tap_is_ignored_while_an_answer_is_in_flight() async {
        let calls = Counter()
        let vm = RequestViewModel(
            item: item("a", state: .pending, receivedAt: t0), now: { t0 + 10 },
            answer: { _, _, _ in
                await calls.bump()
                try? await Task.sleep(for: .milliseconds(100))
                return .sent
            })
        // `async let` does not say which call starts first; start the approve, wait until it is in flight, then tap.
        let first = Task { await vm.answer("approve") }
        while await calls.value == 0 { await Task.yield() }
        await vm.answer("deny")
        await first.value
        #expect(await calls.value == 1)
        #expect(vm.state == .approved)
    }

    @Test func a_pending_answer_says_what_is_being_sent() {
        func answering(_ action: String?) -> RequestViewModel {
            let stored = action.map { DecisionWire(actionID: $0, decidedAt: t0, key: .std, sigD: "x").json() }
            let record = CardRecord(
                hub: "https://hub.example.com", inboxID: "inbox", senderID: "sender", requestID: "a", cardBytes: nil,
                state: .answering, pendingAnswer: stored, receivedAt: t0, expiresAt: t0 + 300, blockedReason: nil)
            return model(InboxItem(id: "x", record: record, card: card(), senderName: "studio mac"))
        }
        #expect(answering("approve").message == "Still sending: Approve")
        #expect(answering("deny").message == "Still sending: Deny")
        #expect(answering(nil).message == "Sending your answer")
        #expect(!answering("approve").canAnswer(now: t0 + 10))
    }

    @Test func a_record_already_answered_elsewhere_says_so() {
        let vm = model(item("a", state: .answeredElsewhere, receivedAt: t0))
        #expect(vm.message == "Answered elsewhere")
    }

    @Test func every_request_has_a_page_even_when_its_card_no_longer_reads() {
        #expect(model(item("a", state: .blocked, receivedAt: t0, card: nil, reason: "bad_signature")).content == .blocked)
        let readable = card()
        #expect(model(item("b", state: .pending, receivedAt: t0, card: readable)).content == .card(readable))
        // Not blocked, but the stored card no longer parses (a stricter parser after an update): its own page.
        #expect(model(item("c", state: .pending, receivedAt: t0, card: nil)).content == .unreadable)
        #expect(model(item("d", state: .approved, receivedAt: t0, card: nil)).content == .unreadable)
    }

    @Test func the_outcome_a_request_opens_with_is_not_announced_again() throws {
        let decided = model(item("a", state: .approved, receivedAt: t0))
        let outcome = try #require(decided.outcome(now: t0 + 10))
        #expect(outcome.meaning == .approved && outcome.text == "Approved")
        #expect(!decided.announces(outcome.text))
        // Opened after its expiry: the line is there from the start.
        let late = model(item("b", state: .pending, receivedAt: t0), now: t0 + 400)
        #expect(late.outcome(now: t0 + 400)?.text == "Expired")
        #expect(!late.announces("Expired"))
        // Nothing to say while a person can still decide, and never for a notice.
        #expect(model(item("c", state: .pending, receivedAt: t0)).outcome(now: t0 + 10) == nil)
        #expect(model(item("d", state: .notice, receivedAt: t0, card: card(kind: .notice))).outcome(now: t0 + 10) == nil)
    }

    @Test func an_outcome_that_happens_while_the_request_is_open_is_announced() async throws {
        let answered = model(item("a", state: .pending, receivedAt: t0))
        #expect(answered.outcome(now: t0 + 10) == nil)
        await answered.answer("approve")
        let outcome = try #require(answered.outcome(now: t0 + 10))
        #expect(outcome.meaning == .approved && outcome.text.hasPrefix("Approved at "))
        #expect(answered.announces(outcome.text))
        // The card runs out while the screen is open.
        let expiring = model(item("b", state: .pending, receivedAt: t0))
        #expect(expiring.outcome(now: t0 + 301)?.text == "Expired")
        #expect(expiring.announces("Expired"))
        // Another phone answered, found by a refresh while the screen is open.
        let elsewhere = model(item("c", state: .pending, receivedAt: t0))
        var record = elsewhere.item.record
        record.state = .answeredElsewhere
        elsewhere.adopt(record)
        #expect(elsewhere.outcome(now: t0 + 10)?.text == "Answered elsewhere")
        #expect(elsewhere.announces("Answered elsewhere"))
    }
}

/// A bundle with an empty Info.plist: no relay, so `AppModel` has no context and no answering.
private func emptyBundle() throws -> Bundle {
    let url = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID().uuidString).bundle")
    try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    try (([:] as [String: String]) as NSDictionary).write(to: url.appendingPathComponent("Info.plist"))
    return try #require(Bundle(url: url))
}

private actor Counter {
    private(set) var value = 0
    @discardableResult func bump() -> Int {
        value += 1
        return value
    }
}

/// A stand-in that follows the real `PairingSession`: a cancel that arrives before the claim returns is
/// remembered, not acted on, and the claim takes the new inbox back itself when it completes (then throws
/// `CancellationError`); a cancel after the claim rolls it back at once. `rollbacks` counts the inboxes taken back.
private actor FakePairing: PairingDriving {
    /// Every call of `cancel()`.
    var cancels = 0
    /// How many times the new inbox was taken back.
    var rollbacks = 0
    /// Every call of `claim()`.
    var claims = 0
    /// Holds `cancel()` open until the stream yields, to stand in for slow network calls.
    var cancelGate: AsyncStream<Void>?
    private var claimReturned = false
    private var cancelRequested = false
    private var finished = false
    var claimGate: AsyncStream<Void>?
    let code: String
    let outcome: Result<SenderRecord, PairingError>
    init(
        code: String = "482915",
        outcome: Result<SenderRecord, PairingError> = .success(
            SenderRecord(hub: "h", inboxID: "i", senderID: "s", name: "studio mac", spk: Data(), pairedAt: 1)),
        gate: AsyncStream<Void>? = nil, cancelGate: AsyncStream<Void>? = nil
    ) {
        self.code = code
        self.outcome = outcome
        claimGate = gate
        self.cancelGate = cancelGate
    }
    func claim() async throws -> String {
        claims += 1
        if let gate = claimGate { for await _ in gate { break } }
        if cancelRequested {
            rollbacks += 1
            finished = true
            throw CancellationError()
        }
        claimReturned = true
        return code
    }
    func waitForConfirmation() async throws -> SenderRecord {
        try await Task.sleep(for: .milliseconds(30))
        return try outcome.get()
    }
    func cancel() async {
        cancels += 1
        if let gate = cancelGate { for await _ in gate { break } }
        guard !finished else { return }
        if claimReturned {
            rollbacks += 1
            finished = true
        } else {
            cancelRequested = true
        }
    }
}

/// A well-formed invite URI is long; any parse failure is enough for the "not an invite" path.
private let badInvite = "https://example.com/not-ripcord"

@MainActor @Suite struct PairViewModelTests {
    private func make(
        _ session: FakePairing, saved: Saver = Saver(), prepared: Bool = true
    ) -> PairViewModel {
        PairViewModel(
            deviceName: "iPhone", prepare: { prepared }, saveDeviceName: { saved.names.append($0) },
            makeSession: { _ in session })
    }

    @Test func pair_view_shows_the_code_in_groups() async throws {
        #expect(PairViewModel.groups("482915") == ["482", "915"])
        #expect(PairViewModel.display("482915") == "482 915")
        let session = FakePairing()
        let saved = Saver()
        let vm = make(session, saved: saved)
        vm.deviceName = "  Test iPhone  "
        await vm.begin(invite: try TestInvite.make())
        #expect(vm.phase == .paired("studio mac"))
        #expect(vm.codeGroups == ["482", "915"])
        #expect(saved.names == ["Test iPhone"])
        #expect(PairViewModel.confirmSentence == "Check that your computer shows the same code, then confirm there.")
    }

    @Test func connecting_names_the_hub_host() async throws {
        #expect(PairViewModel.host(of: "https://hub.example.com") == "hub.example.com")
        #expect(PairViewModel.host(of: "https://hub.example.com:8443/x") == "hub.example.com")
        let vm = make(FakePairing())
        #expect(vm.hubHost == nil)
        await vm.begin(invite: try TestInvite.make())
        #expect(vm.hubHost == "hub.example.com")
    }

    @Test func the_code_shows_while_waiting() async throws {
        let session = FakePairing(outcome: .failure(.declined))
        let vm = make(session)
        let task = Task { await vm.begin(invite: try! TestInvite.make()) }
        try await Task.sleep(for: .milliseconds(10))
        #expect(vm.phase == .showingCode("482915"))
        await task.value
        #expect(vm.phase == .failed(PairViewModel.message(for: PairingError.declined)))
    }

    @Test func an_empty_device_name_is_iPhone() async throws {
        let saved = Saver()
        let vm = make(FakePairing(), saved: saved)
        vm.deviceName = "   "
        await vm.begin(invite: try TestInvite.make())
        #expect(saved.names == ["iPhone"])
    }

    @Test func pasted_text_must_be_a_ripcord_pair_link() async {
        let vm = make(FakePairing())
        vm.submit(text: badInvite)
        #expect(vm.phase == .failed(PairViewModel.notAnInvite))
        await vm.reset()
        vm.submit(text: "ripcord://pair?v=1")
        #expect(vm.phase == .failed(PairViewModel.notAnInvite))
    }

    @Test func errors_are_plain_words() {
        for error in [
            PairingError.declined, .expired, .badConfirmMAC, .noRelayToken, .relayRefused, .network(.unreachable("x")),
            .store("keys"), .biometryNotSetUp,
        ] {
            let text = PairViewModel.message(for: error)
            #expect(text.count > 20 && !text.contains("PairingError"))
        }
        #expect(PairViewModel.message(for: PairingError.declined) != PairViewModel.message(for: PairingError.expired))
    }

    @Test func a_phone_without_face_id_or_touch_id_is_told_what_to_do() {
        let text = PairViewModel.message(for: PairingError.biometryNotSetUp)
        for part in ["Face ID or Touch ID", "set up", "Settings", "pair again"] { #expect(text.contains(part), "\(part)") }
    }

    @Test func cancel_declines_the_pairing_even_after_the_code_shows() async throws {
        let session = FakePairing(outcome: .failure(.declined))
        let vm = make(session)
        let task = Task { await vm.begin(invite: try! TestInvite.make()) }
        try await Task.sleep(for: .milliseconds(10))
        await vm.cancel()
        await task.value
        #expect(await session.rollbacks == 1)
        #expect(vm.phase == .entering)
    }

    @Test func a_relay_refusal_and_a_hub_failure_read_differently() {
        let relay = PairViewModel.message(for: PairingError.relayRefused)
        #expect(relay.contains("relay"))
        #expect(relay != PairViewModel.message(for: PairingError.network(.status(404, code: "not_found", retryAfter: nil))))
        #expect(!PairViewModel.message(for: PairingError.network(.status(404, code: "not_found", retryAfter: nil))).contains("relay"))
    }

    @Test func try_again_after_a_failure_cancels_the_session_once() async throws {
        let session = FakePairing(outcome: .failure(.network(.unreachable("x"))))
        let vm = make(session)
        await vm.begin(invite: try TestInvite.make())
        #expect(vm.phase == .failed(PairViewModel.message(for: PairingError.network(.unreachable("x")))))
        #expect(await session.cancels == 0)
        await vm.reset()
        #expect(await session.cancels == 1)
        #expect(vm.phase == .entering)
        await vm.reset()
        await vm.cancel()
        #expect(await session.cancels == 1)
    }

    @Test func cancel_and_dismissing_after_a_failure_cancel_the_session_once() async throws {
        let session = FakePairing(outcome: .failure(.network(.unreachable("x"))))
        let vm = make(session)
        await vm.begin(invite: try TestInvite.make())
        await vm.cancel()
        await vm.cancel()
        #expect(await session.cancels == 1)
    }

    @Test func a_paired_session_is_not_cancelled_by_leaving_the_screen() async throws {
        let session = FakePairing()
        let vm = make(session)
        await vm.begin(invite: try TestInvite.make())
        await vm.cancel()
        await vm.reset()
        #expect(await session.cancels == 0)
    }

    @Test func cancel_during_the_claim_rolls_the_new_inbox_back() async throws {
        var release: AsyncStream<Void>.Continuation!
        let gate = AsyncStream<Void> { release = $0 }
        let session = FakePairing(gate: gate)
        let vm = make(session)
        let task = Task { await vm.begin(invite: try! TestInvite.make()) }
        try await Task.sleep(for: .milliseconds(10))
        await vm.cancel()
        release.yield()
        await task.value
        // The inbox is taken back exactly once, by the claim when it completes; the screen is back at the start.
        #expect(await session.rollbacks == 1)
        #expect(vm.phase == .entering)
    }

    @Test func a_second_try_again_tap_does_nothing_while_the_first_is_still_cleaning_up() async throws {
        var open: AsyncStream<Void>.Continuation!
        let gate = AsyncStream<Void> { open = $0 }
        let session = FakePairing(outcome: .failure(.network(.unreachable("x"))), cancelGate: gate)
        let vm = make(session)
        await vm.begin(invite: try TestInvite.make())
        let failed = vm.phase
        #expect(failed == .failed(PairViewModel.message(for: PairingError.network(.unreachable("x")))))

        let first = Task { await vm.reset() }
        while await session.cancels == 0 { await Task.yield() }
        // The first reset is waiting for the old session's network calls: a second tap changes nothing.
        await vm.reset()
        #expect(vm.phase == failed)
        open.yield()
        await first.value
        #expect(vm.phase == .entering)
        #expect(await session.cancels == 1)
    }

    @Test func a_new_pairing_waits_for_the_old_sessions_cleanup() async throws {
        var open: AsyncStream<Void>.Continuation!
        let gate = AsyncStream<Void> { open = $0 }
        let old = FakePairing(outcome: .failure(.declined), cancelGate: gate)
        let next = FakePairing()
        let sessions = SessionList([old, next])
        let vm = PairViewModel(
            deviceName: "iPhone", prepare: { true }, saveDeviceName: { _ in }, makeSession: { _ in sessions.take() })
        let first = Task { await vm.begin(invite: try! TestInvite.make()) }
        while await old.claims == 0 { await Task.yield() }
        try await Task.sleep(for: .milliseconds(10))
        // Cancel while the old session's rollback is still on the network.
        let cancelling = Task { await vm.cancel() }
        while await old.cancels == 0 { await Task.yield() }
        #expect(vm.phase == .entering)

        let second = Task { await vm.begin(invite: try! TestInvite.make()) }
        try await Task.sleep(for: .milliseconds(80))
        // The new pairing has not started its claim: the old cleanup would otherwise run beside it.
        #expect(await next.claims == 0)
        open.yield()
        await cancelling.value
        await first.value
        await second.value
        #expect(await next.claims == 1)
        #expect(vm.phase == .paired("studio mac"))
        #expect(await old.rollbacks == 1)
    }

    @Test func no_notification_token_stops_before_the_claim() async throws {
        let session = FakePairing()
        let vm = make(session, prepared: false)
        await vm.begin(invite: try TestInvite.make())
        #expect(vm.phase == .failed(PairViewModel.message(for: PairingError.noRelayToken)))
    }
}

/// Hands out prepared sessions one by one.
@MainActor private final class SessionList {
    private var sessions: [FakePairing]
    init(_ sessions: [FakePairing]) { self.sessions = sessions }
    func take() -> FakePairing { sessions.removeFirst() }
}

@MainActor private final class Saver {
    var names: [String] = []
}

/// The example invite of SPEC section 4.2.
private enum TestInvite {
    static func make() throws -> Invite {
        try Invite.parse(
            "ripcord://pair?v=1&hub=https://hub.example.com&p=pairing-0001&s=AAECAwQFBgcICQoLDA0ODxAREhMUFRYXGBkaGxwdHh8&spk=BDSUeLbTqaI6EXGN03Cz_FP3o3OPkzZwPHV4SLHmLDt5YZhr1NFyUR9F7QKE5dWN3c8slhFqMM-QRPTZEqyYy3k"
        )
    }
}

@MainActor
struct SettingsPairedSinceTests {
    @Test func paired_since_reads_the_date() {
        let vm = SettingsViewModel(
            loadState: { AppState() }, saveDeviceName: { _ in }, removeSender: { _ in }, leaveHub: { _ in },
            clearHistory: {})
        // 2026-11-27 12:00 UTC, so every time zone reads the 27th.
        let pairedAt: UInt64 = 1_795_780_800
        let sender = SenderRecord(hub: "h", inboxID: "i", senderID: "s", name: "studio mac", spk: Data(), pairedAt: pairedAt)
        let expected = Date(timeIntervalSince1970: TimeInterval(pairedAt)).formatted(.dateTime.month(.abbreviated).day().year())
        #expect(vm.pairedSince(sender) == "Paired \(expected)")
        #expect(vm.pairedSince(sender).contains("Nov 27, 2026") || vm.pairedSince(sender).contains("27 Nov 2026"))
    }
}
