import Foundation
import RipcordKit
import Testing
import UserNotifications

@testable import Ripcord

private let t0: UInt64 = 1_795_581_172
private let inboxID = "AAAAAAAAAAAAAAAAAAAAAA"

private func record(_ state: CardState, expiresAt: UInt64 = t0 + 300) -> CardRecord {
    CardRecord(
        hub: "https://hub.example.com", inboxID: inboxID, senderID: inboxID, requestID: inboxID, cardBytes: nil,
        state: state, pendingAnswer: nil, receivedAt: t0, expiresAt: expiresAt, blockedReason: nil)
}

private var push: [AnyHashable: Any] {
    ["s": ["h": "https://hub.example.com", "i": inboxID, "s": inboxID, "r": inboxID, "x": t0 + 300]]
}

/// Old approvals in Notification Center look as if they still waited for an answer.
@Suite struct NotificationTrayTests {
    private func leaves(_ record: CardRecord?, id: String = "n", userInfo: [AnyHashable: Any] = push) -> Bool {
        let one = NotificationTray.Delivered(id: id, userInfo: userInfo)
        return NotificationTray.finished([one], now: t0 + 10, record: { _ in record }) == [id]
    }

    @Test func a_request_that_needs_nobody_any_more_leaves_the_tray() {
        for state in [CardState.approved, .denied, .answeredElsewhere, .withdrawn, .expired] {
            #expect(leaves(record(state)), "\(state)")
        }
        #expect(leaves(record(.pending, expiresAt: t0 + 5)), "it has run out")
    }

    @Test func what_still_matters_stays() {
        // An answer on its way is not one the hub has.
        for state in [CardState.pending, .answering, .notice, .blocked] { #expect(!leaves(record(state)), "\(state)") }
        #expect(!leaves(nil), "a request this iPhone does not know")
        #expect(!leaves(record(.approved), userInfo: [:]), "a notification without a request")
    }

    private let own = AnswerNotice.identifier("one")

    /// `Answered elsewhere: …` may not have been read yet when the inbox is refreshed.
    @Test func the_word_that_an_answer_did_not_count_stays_until_somebody_has_seen_it() {
        for state in [CardState.answeredElsewhere, .expired, .withdrawn, .approved, .denied, .pending] {
            let warning = AnswerNotice(.alreadyDecided, action: "approve", title: "Deploy the site", time: "9:41")
            #expect(!leaves(record(state), id: own, userInfo: warning.userInfo(record(state))), "\(state)")
        }
    }

    @Test func not_sent_yet_leaves_once_the_hub_has_the_answer() {
        let waiting = AnswerNotice.stillSending(title: "Deploy the site")
        for state in [CardState.approved, .denied] {
            #expect(leaves(record(state), id: own, userInfo: waiting.userInfo(record(state))), "\(state)")
        }
        // Still waiting, or never sent: then it is the only word on an answer that did not count.
        for state in [CardState.answering, .expired, .answeredElsewhere, .withdrawn] {
            #expect(!leaves(record(state), id: own, userInfo: waiting.userInfo(record(state))), "\(state)")
        }
    }
}

/// Where no screen shows how an answer ended, a notification does.
@Suite struct AnswerNoticeTests {
    private func notice(_ outcome: AnswerOutcome, _ action: String = "approve") -> AnswerNotice {
        AnswerNotice(outcome, action: action, title: "Deploy the site", time: "9:41")
    }

    @Test func an_answer_the_hub_has_is_confirmed_quietly() {
        #expect(notice(.sent).title == "Approved: Deploy the site")
        #expect(notice(.sent, "deny").title == "Denied: Deploy the site")
        #expect(notice(.sent).body == "Sent at 9:41. The hub has your signed answer.")
        #expect(notice(.sent).isQuiet)
        // Withdrawn, or answered at the computer: the hub says only that nobody has to answer any more.
        #expect(notice(.cancelled).title == "No longer needed: Deploy the site")
        #expect(notice(.cancelled).isQuiet)
    }

    @Test func an_answer_that_did_not_count_is_not_quiet_and_never_reads_as_done() {
        let outcomes: [AnswerOutcome] = [
            .alreadyDecided, .expired, .expiredUnsent, .failed("cancelled"), .failed("not_paired"), .failed("signing"),
            .failed("answer_pending"),
        ]
        for outcome in outcomes {
            let notice = notice(outcome)
            #expect(!notice.isQuiet, "\(outcome)")
            #expect(!notice.title.hasPrefix("Approved") && !notice.body.hasPrefix("Sent"), "\(outcome)")
        }
        #expect(notice(.expired).title == "Expired: Deploy the site")
        #expect(notice(.alreadyDecided).title == "Answered elsewhere: Deploy the site")
    }

    @Test func only_a_kept_answer_is_called_kept() {
        for code in ["cancelled", "not_paired", "bad_response", "error"] {
            #expect(notice(.failed(code)) == AnswerNotice.stillSending(title: "Deploy the site"), "\(code)")
            #expect(notice(.failed(code)).body.contains("kept on this iPhone"), "\(code)")
        }
        for code in ["signing", "keys", "not_answerable", "unknown_request", "storage", "unavailable", "pending_answer"] {
            #expect(notice(.failed(code)).title == "Nothing was sent: Deploy the site", "\(code)")
            #expect(!notice(.failed(code)).body.contains("kept"), "\(code)")
        }
    }

    /// Deny after an Approve that is still on its way: the approval goes out, whatever was tapped last.
    @Test func a_second_answer_is_not_called_kept_while_the_first_is_on_its_way() {
        let second = notice(.failed("answer_pending"), "deny")
        #expect(second.title == "Already answered: Deploy the site")
        #expect(second.body.contains("earlier answer") && !second.body.contains("kept on this iPhone"))
    }

    /// A tap on the notice opens the request it is about.
    @Test func it_names_its_request_as_a_push_does() throws {
        let push = try PushData.parse(AnswerNotice.routing(record(.approved)))
        #expect(push.hub == "https://hub.example.com" && push.expiresAt == t0 + 300)
        #expect([push.inboxID, push.senderID, push.requestID] == [inboxID, inboxID, inboxID])
    }
}

@MainActor @Suite struct AnswerReportTests {
    private let late = AnswerNotice.stillSending(title: "Deploy the site")

    /// Runs one answer that ends once `isDone` says so, and returns the notices in the order they were posted. `place` says
    /// where the person is, each time anyone asks, from the notices posted so far. An answer from the request's `screen`
    /// is not confirmed.
    private func notices(
        _ outcome: AnswerOutcome, isKept: Bool = true, waits: Bool, screen: Bool = false,
        place: @escaping @MainActor ([AnswerNotice]) -> AnswerNotice.Place = { _ in .away },
        until isDone: @escaping @MainActor ([AnswerNotice]) -> Bool = { _ in true }
    ) async -> [AnswerNotice] {
        var posted: [AnswerNotice] = []
        let result = await AnswerNotice.reporting(
            action: "approve", title: "Deploy the site", time: { "9:41" },
            patience: waits ? .milliseconds(5) : .seconds(60), confirms: !screen, place: { place(posted) },
            isKept: { isKept }, post: { posted.append($0) },
            answer: {
                for _ in 0..<200 where !isDone(posted) { try? await Task.sleep(for: .milliseconds(5)) }
                return outcome
            })
        #expect(result == outcome)
        return posted
    }

    @Test func a_quick_answer_gets_one_notice() async {
        #expect(await notices(.sent, waits: false).map(\.title) == ["Approved: Deploy the site"])
    }

    @Test func a_slow_answer_says_so_and_then_how_it_ended() async {
        let posted = await notices(.sent, waits: true, until: { !$0.isEmpty })
        #expect(posted.first == late)
        // Not `Not sent`: the hub may have taken the answer, with only its reply lost, and the computer then goes ahead.
        #expect(late.body == "Your signed answer is kept on this iPhone. Open the request to send it again.")
        #expect(posted.map(\.title) == ["Not confirmed yet: Deploy the site", "Approved: Deploy the site"])
    }

    /// Tapped, watched for a while and then locked: from then on only a notification can say it. What became of the answer
    /// then has to be said too, even if all went well: `Not confirmed yet` must never be the last word on a sent one.
    @Test func it_says_so_as_soon_as_no_screen_does_and_takes_it_back() async {
        var asked = 0
        let posted = await notices(
            .sent, waits: true, screen: true,
            place: { _ in
                asked += 1
                return asked > 3 ? .away : .request
            }, until: { !$0.isEmpty })
        #expect(posted.map(\.title) == ["Not confirmed yet: Deploy the site", "Approved: Deploy the site"])
    }

    @Test func an_answer_from_the_screen_that_went_well_needs_no_notice() async {
        for place in [AnswerNotice.Place.request, .elsewhere, .away] {
            #expect(await notices(.sent, waits: false, screen: true, place: { _ in place }).isEmpty, "\(place)")
        }
    }

    /// Back in the inbox, or in another app, nothing else says that the answer did not count.
    @Test func somebody_who_left_the_request_learns_that_the_answer_did_not_count() async {
        for place in [AnswerNotice.Place.elsewhere, .away] {
            let posted = await notices(.alreadyDecided, waits: false, screen: true, place: { _ in place })
            #expect(posted.map(\.title) == ["Answered elsewhere: Deploy the site"], "\(place)")
        }
        #expect(await notices(.alreadyDecided, waits: false, screen: true, place: { _ in .request }).isEmpty)
    }

    /// The inbox itself shows that an answer is on its way.
    @Test func nobody_in_the_app_is_told_that_an_answer_takes_long() async {
        let started = ContinuousClock.now
        let posted = await notices(
            .sent, waits: true, screen: true, place: { _ in .elsewhere },
            until: { _ in ContinuousClock.now > started + .milliseconds(60) })
        #expect(posted.isEmpty)
    }

    @Test func nothing_is_called_kept_before_it_is_signed_and_stored() async {
        let posted = await notices(.failed("signing"), isKept: false, waits: true)
        #expect(posted.map(\.title) == ["Nothing was sent: Deploy the site"])
    }

    /// iOS ends the background time: the notice from before still says it all.
    @Test func the_same_words_are_not_posted_twice() async {
        #expect(await notices(.failed("cancelled"), waits: true, until: { !$0.isEmpty }) == [late])
    }
}

/// What can keep a request from being noticed although notifications are allowed.
@Suite struct NotificationGapTests {
    private func gaps(
        timeSensitive: UNNotificationSetting = .enabled, lockScreen: UNNotificationSetting = .enabled,
        banners: UNNotificationSetting = .enabled, sounds: UNNotificationSetting = .enabled
    ) -> [NotificationGap] {
        NotificationGap.all(timeSensitive: timeSensitive, lockScreen: lockScreen, banners: banners, sounds: sounds)
    }

    @Test func what_is_off_is_named_the_most_serious_first() {
        #expect(gaps().isEmpty)
        #expect(gaps(sounds: .disabled) == [.sounds])
        #expect(
            gaps(timeSensitive: .disabled, lockScreen: .disabled, banners: .disabled, sounds: .disabled)
                == [.timeSensitive, .lockScreen, .banners, .sounds])
    }

    @Test func what_this_iphone_does_not_have_is_no_gap() {
        #expect(gaps(timeSensitive: .notSupported, lockScreen: .notSupported, banners: .notSupported, sounds: .notSupported).isEmpty)
    }

    @Test func every_gap_says_what_it_costs() {
        #expect(Set(NotificationGap.allCases.map(\.text)).count == 4)
        #expect(NotificationGap.timeSensitive.text.contains("Focus"))
    }
}
