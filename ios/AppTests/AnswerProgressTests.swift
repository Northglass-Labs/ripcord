import Foundation
import RipcordCore
import RipcordKit
import SwiftUI
import Testing

@testable import Ripcord

private let t0: UInt64 = 1_795_581_172

/// An answer whose end the test decides.
private actor AnswerGate {
    private var continuation: CheckedContinuation<AnswerOutcome, Never>?
    var isWaiting: Bool { continuation != nil }

    func outcome() async -> AnswerOutcome { await withCheckedContinuation { continuation = $0 } }

    func end(_ outcome: AnswerOutcome) {
        continuation?.resume(returning: outcome)
        continuation = nil
    }
}

/// From the tap to the hub's word: what the request screen may say, and when. The rule behind all of it: nothing says,
/// looks or feels as if the answer went out before the hub has it.
@MainActor @Suite struct AnswerProgressTests {
    private final class Clock { var now: UInt64 = t0 + 10 }
    private let clock = Clock()
    private let gate = AnswerGate()

    private func model(
        _ state: CardState = .pending, auth: CardAuth = .unlock, kind: CardKind = .approval, stored: String? = nil,
        biometry: BiometryKind = .faceID
    ) -> RequestViewModel {
        let card = Card(
            kind: kind, requestID: "r", title: "Deploy the site", body: "Body", fields: [], severity: .info,
            actions: kind == .approval
                ? [
                    CardAction(id: "approve", label: "Approve", style: "primary"),
                    CardAction(id: "deny", label: "Deny", style: "danger"),
                ] : [],
            auth: auth, source: nil, createdAt: t0, expiresAt: t0 + 300)
        let record = CardRecord(
            hub: "https://hub.example.com", inboxID: "inbox", senderID: "sender", requestID: "r", cardBytes: nil,
            state: state, pendingAnswer: stored.map(signed), receivedAt: t0, expiresAt: t0 + 300, blockedReason: nil)
        let clock = self.clock, gate = self.gate
        return RequestViewModel(
            item: InboxItem(id: "r", record: record, card: card, senderName: "studio mac"), now: { clock.now },
            answer: { _, _, _ in await gate.outcome() }, biometry: biometry)
    }

    private func signed(_ action: String) -> Data { DecisionWire(actionID: action, decidedAt: t0, key: .std, sigD: "x").json() }

    /// Taps, and returns once the answer is on its way.
    private func tap(_ action: String, _ vm: RequestViewModel) async -> Task<Void, Never> {
        let task = Task { await vm.answer(action) }
        while await !gate.isWaiting { await Task.yield() }
        return task
    }

    /// The inbox's newer record for the request.
    private func refresh(_ vm: RequestViewModel, _ state: CardState, stored: String? = nil) {
        var record = vm.item.record
        record.state = state
        record.pendingAnswer = stored.map(signed)
        vm.adopt(record)
    }

    @Test(arguments: ["approve", "deny"]) func nothing_looks_sent_before_the_hub_has_the_answer(action: String) async {
        let vm = model()
        let task = await tap(action, vm)
        #expect(vm.sending(now: clock.now)?.title == "Sending your answer: \(action == "approve" ? "Approve" : "Deny")")
        #expect(vm.outcome(now: clock.now) == nil)
        #expect(!vm.hasLanded)
        #expect(vm.answeredAt == nil)
        refresh(vm, .answering, stored: action)
        #expect(vm.outcome(now: clock.now) == nil && !vm.hasLanded, "signed and stored is not sent")
        await gate.end(.sent)
        await task.value
        #expect(vm.hasLanded)
        #expect(vm.sending(now: clock.now) == nil)
    }

    @Test(arguments: ["approve", "deny"]) func the_receipt_says_what_when_and_that_the_hub_has_it(action: String) async throws {
        let vm = model()
        let task = await tap(action, vm)
        await gate.end(.sent)
        await task.value
        let receipt = try #require(vm.outcome(now: clock.now))
        #expect(receipt.text.hasPrefix(action == "approve" ? "Approved at " : "Denied at "))
        #expect(vm.outcomeDetail(receipt.meaning) == "Sent. The hub has your signed answer.")
        #expect(vm.ending == .landed)
    }

    @Test func a_request_opened_after_it_was_answered_shows_its_receipt_without_a_burst() {
        let vm = model(.approved)
        #expect(vm.outcome(now: clock.now)?.text == "Approved")
        #expect(!vm.hasLanded)
    }

    @Test func a_slow_answer_is_called_kept_only_once_it_is_known_to_be_stored() async {
        let vm = model()
        let task = await tap("approve", vm)
        clock.now += 30
        #expect(vm.sending(now: clock.now)?.isLate == false, "nobody knows yet that it is stored")
        #expect(vm.barDetail(now: clock.now) == nil)
        refresh(vm, .answering, stored: "approve")
        #expect(vm.sending(now: clock.now)?.isLate == false, "most answers take well under a second more")
        clock.now += RequestViewModel.patience
        #expect(vm.sending(now: clock.now)?.title == "Still sending: Approve")
        #expect(vm.barDetail(now: clock.now)?.contains("kept on this iPhone") == true)
        await gate.end(.sent)
        await task.value
        #expect(vm.hasLanded)
    }

    @Test func an_answer_ios_paused_stays_on_its_way_and_lands_when_it_is_resumed() async {
        let vm = model()
        let task = await tap("deny", vm)
        refresh(vm, .answering, stored: "deny")
        await gate.end(.failed("cancelled"))
        await task.value
        #expect(vm.sending(now: clock.now)?.title == "Still sending: Deny")
        #expect(!vm.canAnswer(now: clock.now), "the stored answer goes out; there is nothing to decide again")
        refresh(vm, .denied)
        #expect(vm.hasLanded)
        #expect(vm.outcome(now: clock.now)?.meaning == .denied)
    }

    /// iOS can end the first try before the screen has read that the answer is stored.
    @Test func an_answer_ios_paused_at_once_is_not_asked_for_again() async {
        let vm = model()
        let task = await tap("deny", vm)
        await gate.end(.failed("cancelled"))
        await task.value
        #expect(vm.sending(now: clock.now)?.title == "Still sending: Deny")
        #expect(!vm.canAnswer(now: clock.now))
    }

    /// The signed answer is stored whatever became of the try, so it is the only one this iPhone can still send.
    @Test(arguments: ["unauthorized", "not_paired", "bad_response", "error"])
    func a_try_that_failed_does_not_bring_the_buttons_back(code: String) async throws {
        let vm = model()
        let task = await tap("approve", vm)
        await gate.end(.failed(code))
        await task.value
        #expect(!vm.canAnswer(now: clock.now))
        #expect(vm.ending == .failed)
        let sending = try #require(vm.sending(now: clock.now))
        #expect(sending.title == "Not confirmed yet: Approve")
        #expect(sending.detail?.contains("kept on this iPhone") == true)
        refresh(vm, .pending)
        refresh(vm, .answering, stored: "approve")
        #expect(vm.sending(now: clock.now) == sending, "an older copy, and one that says no more")
        refresh(vm, .approved)
        #expect(vm.hasLanded)
    }

    /// Approved on the notification, then Deny on the screen: the approval goes out, and the screen has to say so.
    @Test func a_tap_after_the_other_answer_was_signed_shows_the_one_that_goes_out() async throws {
        let vm = model()
        let task = await tap("deny", vm)
        await gate.end(.failed("answer_pending"))
        await task.value
        #expect(!vm.canAnswer(now: clock.now))
        let sending = try #require(vm.sending(now: clock.now))
        #expect(sending.title == "Still sending: Approve")
        #expect(sending.detail?.contains("your last tap was not sent") == true)
    }

    @Test func a_copy_read_before_the_hub_had_the_answer_does_not_bring_the_wait_back() async {
        let vm = model()
        let task = await tap("approve", vm)
        await gate.end(.sent)
        await task.value
        refresh(vm, .answering, stored: "approve")
        refresh(vm, .pending)
        #expect(vm.state == .approved && vm.hasLanded)
    }

    @Test func a_stored_answer_found_on_opening_is_shown_as_on_its_way() {
        let vm = model(.answering, stored: "approve")
        #expect(vm.sending(now: clock.now) == .init(action: "approve", progress: .late))
        #expect(!vm.hasLanded)
    }

    /// `Try now`: the same answer goes out like the first time, except that it is known to be stored from the start.
    @Test(arguments: ["unauthorized", nil]) func a_stored_answer_can_be_sent_once_more(refusedWith code: String?) async {
        let vm = model(code == nil ? .answering : .pending, stored: code == nil ? "deny" : nil)
        if let code {
            let first = await tap("deny", vm)
            await gate.end(.failed(code))
            await first.value
        }
        let again = Task { await vm.tryAgain() }
        while await !gate.isWaiting { await Task.yield() }
        #expect(vm.sending(now: clock.now)?.title == "Sending your answer: Deny")
        clock.now += RequestViewModel.patience
        #expect(vm.sending(now: clock.now)?.title == "Still sending: Deny")
        await gate.end(.sent)
        await again.value
        #expect(vm.state == .denied && vm.hasLanded)
    }

    @Test func there_is_nothing_to_send_again_before_an_answer_is_stored() async {
        let vm = model()
        await vm.tryAgain()
        #expect(vm.canAnswer(now: clock.now) && vm.ending == nil, "it would have waited for the hub")
    }

    @Test func another_try_that_got_through_first_ends_the_wait_once() async {
        let vm = model()
        let task = await tap("approve", vm)
        refresh(vm, .answering, stored: "approve")
        refresh(vm, .approved)
        #expect(vm.hasLanded)
        await gate.end(.alreadyDecided)
        await task.value
        #expect(vm.state == .approved && vm.ending == .landed, "the first try's late word changes nothing")
    }

    @Test func a_request_that_runs_out_during_its_answer_is_not_called_expired_yet() async {
        let vm = model()
        let task = await tap("approve", vm)
        clock.now = t0 + 301
        #expect(vm.outcome(now: clock.now) == nil, "the answer may still have reached the hub")
        await gate.end(.expired)
        await task.value
        #expect(vm.outcome(now: clock.now)?.text == "Expired")
        #expect(vm.ending == .tooLate)
    }

    @Test func how_an_answer_ended_decides_what_the_person_feels() async {
        let endings: [(AnswerOutcome, RequestViewModel.Ending?)] = [
            (.sent, .landed), (.alreadyDecided, .tooLate), (.cancelled, .tooLate), (.expired, .tooLate), (.expiredUnsent, .tooLate),
            (.failed("signing"), .failed), (.failed("unreachable"), .failed), (.failed("cancelled"), nil),
        ]
        for (outcome, ending) in endings {
            let vm = model()
            let task = await tap("approve", vm)
            #expect(vm.ending == nil)
            await gate.end(outcome)
            await task.value
            #expect(vm.ending == ending, "\(outcome)")
        }
    }

    @Test func what_both_answers_need_is_said_once_for_both() {
        #expect(model(auth: .biometric).barDetail(now: clock.now) == "Either answer needs Face ID")
        #expect(model(auth: .biometric, biometry: .touchID).barDetail(now: clock.now) == "Either answer needs Touch ID")
        #expect(model(auth: .biometric, biometry: .none).barDetail(now: clock.now) == "Either answer needs Face ID or Touch ID")
        #expect(model(auth: .unlock).barDetail(now: clock.now) == nil)
        #expect(model(.notice, kind: .notice).barDetail(now: clock.now) == nil)
    }

    @Test func the_burst_starts_and_ends_with_nothing_and_stays_in_its_square() {
        let square = CGRect(x: 0, y: 0, width: BurstShape.side, height: BurstShape.side)
        for part in BurstShape.Part.allCases {
            #expect(BurstShape(part: part, progress: 0).path(in: square).isEmpty)
            #expect(BurstShape(part: part, progress: 1).path(in: square).isEmpty)
            for step in 1..<20 {
                let drawn = BurstShape(part: part, progress: CGFloat(step) / 20).path(in: square)
                #expect(!drawn.isEmpty && square.contains(drawn.boundingRect), "\(part) \(step)")
            }
        }
    }
}
