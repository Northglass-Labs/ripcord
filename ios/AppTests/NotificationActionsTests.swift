import Foundation
import RipcordCore
import RipcordKit
import Testing
import UIKit
import UserNotifications

@testable import Ripcord

private let t0: UInt64 = 1_795_581_172

private func card(auth: CardAuth = .unlock, kind: CardKind = .approval) -> Card {
    Card(
        kind: kind, requestID: "r", title: "Deploy the site", body: "Push main to production",
        fields: [CardField(k: "Branch", v: "main")], severity: .warning,
        actions: kind == .approval
            ? [
                CardAction(id: "approve", label: "Approve", style: "primary"),
                CardAction(id: "deny", label: "Deny", style: "danger"),
            ] : [],
        auth: kind == .approval ? auth : .none, source: nil, createdAt: t0, expiresAt: t0 + 300)
}

private func record(_ state: CardState) -> CardRecord {
    CardRecord(
        hub: "https://hub.example.com", inboxID: "inbox", senderID: "sender", requestID: "r", cardBytes: Data("{}".utf8),
        state: state, pendingAnswer: nil, receivedAt: t0, expiresAt: t0 + 300, blockedReason: nil)
}

/// The paired sender of `record(_:)`.
private func pairedSender() -> SenderRecord {
    SenderRecord(
        hub: "https://hub.example.com", inboxID: "inbox", senderID: "sender", name: "studio mac",
        spk: Data(repeating: 4, count: 65), pairedAt: t0)
}

/// A delivered notification's text.
private func shown(title: String, subtitle: String, body: String) -> UNNotificationContent {
    let content = UNMutableNotificationContent()
    content.title = title
    content.subtitle = subtitle
    content.body = body
    return content
}

/// What the notification service extension writes for `card()` from `pairedSender()`, spelled out.
private func genuine() -> UNNotificationContent {
    shown(title: "Deploy the site", subtitle: "Warning · studio mac", body: "Push main to production\nBranch: main")
}

/// The plan for a notification that shows the app's own text, unless `delivered` says otherwise.
private func plan(
    _ action: String, _ record: CardRecord?, _ card: Card?, sender: SenderRecord? = pairedSender(),
    delivered: UNNotificationContent = genuine()
) -> NotificationPlan {
    NotificationActions.plan(action: action, record: record, card: card, sender: sender, delivered: delivered)
}

@Suite struct NotificationActionPlanTests {
    private let id = "https://hub.example.com/inbox/r"
    private let tap = UNNotificationDefaultActionIdentifier

    @Test func unlock_actions_answer_in_the_background() {
        for action in ["approve", "deny"] {
            #expect(plan(action, record(.pending), card()) == .answer(action))
            #expect(plan(action, record(.answering), card()) == .answer(action))
        }
    }

    @Test func biometric_cards_open_the_app_for_every_action() {
        for action in ["review", "deny", "approve", tap] {
            #expect(plan(action, record(.pending), card(auth: .biometric)) == .open(id))
        }
    }

    @Test func a_tap_opens_the_request() {
        #expect(plan(tap, record(.pending), card()) == .open(id))
        #expect(plan(tap, record(.approved), card()) == .open(id))
    }

    @Test func blocked_or_unknown_records_are_never_actionable() {
        for action in ["approve", "deny", "review", tap] {
            #expect(plan(action, record(.blocked), nil) == .open(id))
            #expect(plan(action, nil, nil) == .openInbox)
        }
    }

    @Test func settled_or_notice_records_are_not_answered_from_a_banner() {
        for state in [CardState.approved, .denied, .expired, .withdrawn, .answeredElsewhere] {
            #expect(plan("approve", record(state), card()) == .open(id))
        }
        #expect(plan("approve", record(.notice), card(kind: .notice)) == .open(id))
    }

    @Test func an_unreadable_card_is_never_answered() {
        #expect(plan("approve", record(.pending), nil) == .open(id))
    }

    @Test func dismissing_does_nothing() {
        #expect(plan(UNNotificationDismissActionIdentifier, record(.pending), card()) == .ignore)
    }

    @Test func an_unknown_action_opens_the_request() {
        #expect(plan("snooze", record(.pending), card()) == .open(id))
    }

    // A hostile relay can send its own notification for a real request: any text, the unlock category, the real `s`
    // and collapse ID, and no mutable-content, so the extension never runs. Its Approve and Deny must never answer.

    @Test func a_forged_title_is_never_answered() {
        let forged = shown(title: "Deploy the docs", subtitle: "Warning · studio mac", body: "Push main to production\nBranch: main")
        for action in ["approve", "deny"] {
            #expect(plan(action, record(.pending), card(), delivered: forged) == .open(id))
        }
    }

    @Test func a_forged_subtitle_is_never_answered() {
        for subtitle in ["Warning · CI runner", "studio mac", ""] {
            let forged = shown(title: "Deploy the site", subtitle: subtitle, body: "Push main to production\nBranch: main")
            #expect(plan("approve", record(.pending), card(), delivered: forged) == .open(id), "\(subtitle)")
        }
    }

    @Test func a_forged_body_is_never_answered() {
        for body in ["Push main to production\nBranch: release", "Push main to production", ""] {
            let forged = shown(title: "Deploy the site", subtitle: "Warning · studio mac", body: body)
            #expect(plan("approve", record(.pending), card(), delivered: forged) == .open(id), "\(body)")
        }
    }

    @Test func a_notification_without_the_extensions_text_is_never_answered() {
        // The relay's fixed alert, as a push that skipped the extension shows it, and a notification with no text.
        for delivered in [shown(title: "", subtitle: "", body: "Ripcord: new request"), shown(title: "", subtitle: "", body: "")] {
            for action in ["approve", "deny"] {
                #expect(plan(action, record(.pending), card(), delivered: delivered) == .open(id))
            }
        }
    }

    @Test func without_the_paired_sender_nothing_is_answered() {
        #expect(plan("approve", record(.pending), card(), sender: nil) == .open(id))
    }

    @Test func the_extensions_own_text_is_answered() {
        // The case above, rendered by the extension's own functions for the archived record.
        let rendered = shown(
            title: NotificationOpener.title(card()), subtitle: NotificationOpener.subtitle(card(), sender: pairedSender()),
            body: NotificationOpener.body(card()))
        #expect(plan("approve", record(.pending), card(), delivered: rendered) == .answer("approve"))
        #expect(plan("deny", record(.answering), card(), delivered: genuine()) == .answer("deny"))
    }
}

/// Decodes nothing: `UNNotification` and `UNNotificationResponse` have no public initialiser but the one for a coder.
private final class EmptyCoder: NSKeyedArchiver {
    override func decodeObject(forKey key: String) -> Any? { nil }
    override func decodeInt64(forKey key: String) -> Int64 { 0 }
}

/// The delegate as the system calls it: through the Objective-C method, with a completion handler.
@MainActor @Suite struct NotificationDelegateTests {
    private func tapped() throws -> UNNotificationResponse {
        let request = UNNotificationRequest(identifier: "r", content: genuine(), trigger: nil)
        let notification = try #require(UNNotification(coder: EmptyCoder(requiringSecureCoding: false)))
        notification.setValue(request, forKey: "request")
        let response = try #require(UNNotificationResponse(coder: EmptyCoder(requiringSecureCoding: false)))
        response.setValue(notification, forKey: "notification")
        response.setValue(UNNotificationDefaultActionIdentifier, forKey: "actionIdentifier")
        return response
    }

    /// UIKit finishes opening the app inside this handler, and stops the app when that is not the main thread.
    @Test func a_tap_is_finished_on_the_main_thread() async throws {
        let actions = NotificationActions(model: AppModel(fixture: .inboxMixed))
        let response = try tapped()
        let onMain = await withCheckedContinuation { continuation in
            (actions as any UNUserNotificationCenterDelegate).userNotificationCenter?(
                .current(), didReceive: response,
                withCompletionHandler: { continuation.resume(returning: Thread.isMainThread) })
        }
        #expect(onMain)
    }

    @Test func a_banner_in_the_app_is_decided_on_the_main_thread() async throws {
        let actions = NotificationActions(model: AppModel(fixture: .inboxMixed))
        let notification = try tapped().notification
        let (options, onMain) = await withCheckedContinuation { continuation in
            (actions as any UNUserNotificationCenterDelegate).userNotificationCenter?(
                .current(), willPresent: notification,
                withCompletionHandler: { continuation.resume(returning: ($0, Thread.isMainThread)) })
        }
        #expect(onMain)
        // The fixture model holds no record for this notification, so nothing is shown.
        #expect(options.isEmpty)
    }
}

@Suite struct NotificationPresentationTests {
    @Test func verified_requests_show_a_banner_and_play_a_sound() {
        for state in [CardState.pending, .answering, .approved, .notice] {
            #expect(NotificationActions.presentation(record: record(state)) == [.banner, .list, .sound])
        }
    }

    @Test func blocked_or_unknown_requests_show_nothing() {
        #expect(NotificationActions.presentation(record: record(.blocked)).isEmpty)
        #expect(NotificationActions.presentation(record: nil).isEmpty)
    }
}


@MainActor private final class FakeTasks: BackgroundTasking {
    var expiration: (@MainActor () -> Void)?
    var begun = 0
    var ended: [UIBackgroundTaskIdentifier] = []
    var isHeld: Bool { begun == 1 && ended.isEmpty }
    func begin(name: String, expiration: @escaping @MainActor () -> Void) -> UIBackgroundTaskIdentifier {
        begun += 1
        self.expiration = expiration
        return UIBackgroundTaskIdentifier(rawValue: 41)
    }
    func end(_ identifier: UIBackgroundTaskIdentifier) { ended.append(identifier) }
}

@MainActor @Suite struct BackgroundAnswerTests {
    private func pending(_ requestID: String) -> CardRecord {
        var stored = record(.pending)
        stored.requestID = requestID
        return stored
    }

    @Test func a_lock_screen_answer_sets_the_badge_to_what_still_waits() async throws {
        let archive = CardArchive(
            directory: FileManager.default.temporaryDirectory.appendingPathComponent("ripcord-badge-\(UUID().uuidString)"))
        let answered = pending("answered")
        try archive.put(answered)
        try archive.put(pending("still-waiting"))
        let tasks = FakeTasks()
        var badges: [Int] = []
        var assertionsEndedAtBadge: [Int] = []
        await NotificationActions.answerInBackground(
            InboxItem(id: answered.itemID, record: answered, card: nil, senderName: ""), action: "approve",
            now: t0, tasks: tasks,
            answer: { item, _, _ in
                // As `Answering` does, the signed answer is stored before it is posted: the record no longer waits.
                var sent = item.record
                sent.state = .approved
                try? archive.put(sent)
                return .sent
            },
            waitingCount: { try? archive.waitingCount(now: t0) },
            setBadge: { count in
                badges.append(count)
                assertionsEndedAtBadge.append(tasks.ended.count)
            })
        #expect(badges == [1])
        // Set inside the background assertion, which ends once afterwards.
        #expect(assertionsEndedAtBadge == [0])
        #expect(tasks.ended.count == 1)
    }

    @Test func without_storage_the_badge_is_left_alone() async {
        let stored = pending("a")
        var badges: [Int] = []
        await NotificationActions.answerInBackground(
            InboxItem(id: stored.itemID, record: stored, card: nil, senderName: ""), action: "deny", now: t0,
            tasks: FakeTasks(),
            answer: { _, _, _ in .sent }, waitingCount: { nil }, setBadge: { badges.append($0) })
        #expect(badges.isEmpty)
    }
}

/// People lock the phone as soon as they have tapped, and iOS then pauses an app that has not asked for time.
@MainActor @Suite struct InAppAnswerTests {
    private func item() -> InboxItem {
        let stored = record(.pending)
        return InboxItem(id: stored.itemID, record: stored, card: nil, senderName: "")
    }

    @Test func the_answer_is_sent_inside_the_background_time_and_its_outcome_returned() async {
        let tasks = FakeTasks()
        let outcome = await NotificationActions.answerInBackground(
            item(), action: "approve", now: t0, tasks: tasks,
            answer: { _, _, _ in await tasks.isHeld ? .sent : .failed("no background time") },
            waitingCount: { nil }, setBadge: { _ in })
        #expect(outcome == .sent)
        #expect(tasks.ended.count == 1)
    }

    /// The signed answer is stored before it is sent, so a stopped answer goes out at the next foreground.
    @Test func when_the_background_time_runs_out_the_answer_stops() async {
        let tasks = FakeTasks()
        let outcome = await NotificationActions.answerInBackground(
            item(), action: "deny", now: t0, tasks: tasks,
            answer: { _, _, _ in
                await tasks.expiration?()
                return Task.isCancelled ? .failed("cancelled") : .sent
            },
            waitingCount: { nil }, setBadge: { _ in })
        #expect(outcome == .failed("cancelled"))
        #expect(tasks.ended.count == 1)
    }

    /// The request screen's own model answers this way.
    @Test func the_request_screen_answers_with_background_time() async throws {
        let empty = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID().uuidString).bundle")
        try FileManager.default.createDirectory(at: empty, withIntermediateDirectories: true)
        let app = AppModel(bundle: try #require(Bundle(url: empty)))
        let tasks = FakeTasks()
        await app.makeRequestViewModel(item(), tasks: tasks).answer("approve")
        #expect(tasks.begun == 1)
        #expect(tasks.ended.count == 1)
    }
}

@MainActor @Suite struct BackgroundAssertionTests {
    @Test func the_expiry_handler_cancels_the_work_and_ends_the_task() {
        let tasks = FakeTasks()
        let assertion = BackgroundAssertion(tasks: tasks)
        var cancelled = 0
        assertion.begin(name: "t") { cancelled += 1 }
        tasks.expiration?()
        #expect(cancelled == 1)
        #expect(tasks.ended == [UIBackgroundTaskIdentifier(rawValue: 41)])
    }

    @Test func the_task_is_ended_once_when_the_work_finishes_after_the_handler_ran() {
        let tasks = FakeTasks()
        let assertion = BackgroundAssertion(tasks: tasks)
        assertion.begin(name: "t") {}
        tasks.expiration?()
        assertion.end()
        assertion.end()
        #expect(tasks.ended.count == 1)
    }

    @Test func the_normal_path_ends_the_task_and_a_late_handler_does_not_end_it_again() {
        let tasks = FakeTasks()
        let assertion = BackgroundAssertion(tasks: tasks)
        assertion.begin(name: "t") {}
        assertion.end()
        tasks.expiration?()
        #expect(tasks.ended.count == 1)
    }
}
