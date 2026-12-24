import RipcordCore
import RipcordKit
import UIKit
import UserNotifications

/// What to do with a notification action. Decided from the archived record and the text the notification showed: the
/// payload names a request, but never chooses what may be answered.
enum NotificationPlan: Equatable {
    /// Sign and send this answer (`approve` or `deny`) without opening the app.
    case answer(String)
    /// Show this request (an inbox item ID) in the app: at once for a tap, and the next time the app comes to the
    /// front for Approve or Deny on an `unlock` card, which iOS handles in the background.
    case open(String)
    /// Open the inbox: there is no verified record to show.
    case openInbox
    /// Nothing to do.
    case ignore
}

/// The notification centre's delegate. A banner's Approve and Deny answer a verified `unlock` card in the background,
/// and only when the banner showed the text the notification service extension writes for that card; everything else
/// opens the request in the app, where a person taps. Failure is closed: the delegate acts on the archived record that
/// the app or the extension verified, never on `userInfo`, and a blocked or unknown request is never actionable.
@MainActor
final class NotificationActions: NSObject, UNUserNotificationCenterDelegate {
    private let model: AppModel

    init(model: AppModel) {
        self.model = model
        super.init()
    }

    /// The decision table. `record` is the archived record for the push's request, `card` its parsed card, `sender`
    /// the paired sender that signed it, and `delivered` the notification as the person saw it.
    nonisolated static func plan(
        action: String, record: CardRecord?, card: Card?, sender: SenderRecord?, delivered: UNNotificationContent
    ) -> NotificationPlan {
        if action == UNNotificationDismissActionIdentifier { return .ignore }
        guard let record else { return .openInbox }
        let id = record.itemID
        guard action == "approve" || action == "deny" else { return .open(id) }
        // Only a card whose auth is `unlock` can be answered without the app (a biometric card needs Face ID, which
        // a background action cannot show), and only while it still waits for an answer.
        guard record.state == .pending || record.state == .answering, let card, card.kind == .approval,
            card.auth == .unlock
        else { return .open(id) }
        // The relay holds the APNs key, so it can deliver a notification of its own for a real request: any text, this
        // category and the real routing data, with no mutable-content, so the extension never runs. Text that equals
        // what the extension renders for the archived card is text the person saw, because the relay cannot read the
        // card; anything else opens the request, where the app shows the verified card.
        guard let sender, shows(delivered, card: card, sender: sender) else { return .open(id) }
        return .answer(action)
    }

    /// True when the notification's title, subtitle and body are exactly what the notification service extension
    /// writes for `card` from `sender` (`NotificationOpener`'s rendering, hidden characters shown).
    nonisolated static func shows(_ delivered: UNNotificationContent, card: Card, sender: SenderRecord) -> Bool {
        delivered.title == NotificationOpener.title(card)
            && delivered.subtitle == NotificationOpener.subtitle(card, sender: sender)
            && delivered.body == NotificationOpener.body(card)
    }

    /// What the archive holds for the request a push names: the record, its card, and the paired sender that signed
    /// it. Nil without a record. The payload only locates the record.
    private struct Archived {
        let record: CardRecord
        let card: Card?
        let sender: SenderRecord?
    }

    private func archived(_ userInfo: [AnyHashable: Any]) -> Archived? {
        guard let context = model.context, let push = try? PushData.parse(userInfo),
            let record = try? context.archive.record(hub: push.hub, inboxID: push.inboxID, requestID: push.requestID)
        else { return nil }
        let sender = (try? context.state.load())?.senders.first {
            $0.hub == record.hub && $0.inboxID == record.inboxID && $0.senderID == record.senderID
        }
        return Archived(record: record, card: record.cardBytes.flatMap { try? Card.parse($0) }, sender: sender)
    }

    // Both methods take a completion handler and call it on the main thread. Their `async` forms are shorter and wrong
    // here: they call the handler from a background thread. UIKit finishes opening the app from a tapped notification
    // inside that handler, and stops the app when it is not on the main thread.

    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse,
        withCompletionHandler completionHandler: @escaping () -> Void
    ) {
        let action = response.actionIdentifier
        let content = Unchecked(response.notification.request.content)
        let finish = Unchecked(completionHandler)
        Task { @MainActor in
            await handle(action: action, delivered: content.value)
            finish.value()
        }
    }

    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter, willPresent notification: UNNotification,
        withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void
    ) {
        let userInfo = Unchecked(notification.request.content.userInfo)
        let finish = Unchecked(completionHandler)
        Task { @MainActor in
            finish.value(presentation(userInfo: userInfo.value))
        }
    }

    private func handle(action: String, delivered: UNNotificationContent) async {
        let found = archived(delivered.userInfo)
        switch Self.plan(
            action: action, record: found?.record, card: found?.card, sender: found?.sender, delivered: delivered)
        {
        case .ignore: return
        case .openInbox: model.show(itemID: nil)
        case .open(let id): model.show(itemID: id)
        case .answer(let answer):
            guard let record = found?.record else { return }
            await answerInBackground(record, title: delivered.title, action: answer)
        }
    }

    /// A banner and a sound only for a request with a record that is neither blocked nor missing. A blocked or unknown
    /// request shows nothing in the foreground, and the inbox lists a blocked record. The banner's text is the
    /// extension's, unless the relay sent a notification of its own; its actions then open the request (see `plan`).
    nonisolated static func presentation(record: CardRecord?) -> UNNotificationPresentationOptions {
        guard let record, record.state != .blocked else { return [] }
        return [.banner, .list, .sound]
    }

    private func presentation(userInfo: [AnyHashable: Any]) -> UNNotificationPresentationOptions {
        Self.presentation(record: archived(userInfo)?.record)
    }

    /// Answers a request from its notification, without opening the app. iOS takes that notification away at the tap, so
    /// another one says how the answer ended. `title` is the verified title the notification showed (see `plan`).
    private func answerInBackground(_ record: CardRecord, title: String, action: String) async {
        guard let answering = model.answering else { return }
        let archive = model.context?.archive
        await Self.answerInBackground(
            InboxItem(id: record.itemID, record: record, card: nil, senderName: ""), action: action,
            now: UInt64(Date().timeIntervalSince1970),
            answer: { item, action, now in
                await AnswerNotice.reporting(record, title: title, action: action, archive: archive) {
                    await answering.answer(item, action: action, now: now)
                }
            },
            waitingCount: { try? archive?.waitingCount(now: UInt64(Date().timeIntervalSince1970)) },
            setBadge: AppBadge.set)
    }

    /// Signs and posts inside a background task assertion, so an answer goes on when the app is not on screen (from the
    /// lock screen, or when the phone is locked right after a tap), then sets the app icon badge to the requests still waiting:
    /// the answered one no longer counts, so the badge drops now rather than at the next push or the next time the
    /// inbox opens. When the system ends the assertion the post is cancelled; the signed decision stays in the record
    /// and `resumePending` posts it at the next foreground. `waitingCount` is nil without storage, and the badge is then
    /// left alone.
    @discardableResult
    static func answerInBackground(
        _ item: InboxItem, action: String, now: UInt64, tasks: BackgroundTasking = UIApplication.shared,
        answer: @escaping @Sendable (InboxItem, String, UInt64) async -> AnswerOutcome,
        waitingCount: () -> Int?, setBadge: (Int) async -> Void
    ) async -> AnswerOutcome {
        let assertion = BackgroundAssertion(tasks: tasks)
        let outcome = await assertion.run("ripcord-answer") { await answer(item, action, now) }
        // A cancelled or still-pending outcome is not an error: the record stays `answering` and is resumed. Either way
        // it no longer waits for a person.
        if let count = waitingCount() { await setBadge(count) }
        assertion.end()
        return outcome
    }
}

/// The app icon badge: the number of requests waiting for an answer. The extension sets it when a
/// request arrives, the app after every refresh and every answer.
enum AppBadge {
    /// A failed update is not worth interrupting anyone for; the next refresh or answer sets it again.
    static func set(_ count: Int) async {
        try? await UNUserNotificationCenter.current().setBadgeCount(count)
    }
}

/// What a background assertion needs from UIKit, so a test can stand in for it.
@MainActor
protocol BackgroundTasking {
    func begin(name: String, expiration: @escaping @MainActor () -> Void) -> UIBackgroundTaskIdentifier
    func end(_ identifier: UIBackgroundTaskIdentifier)
}

extension UIApplication: BackgroundTasking {
    func begin(name: String, expiration: @escaping @MainActor () -> Void) -> UIBackgroundTaskIdentifier {
        beginBackgroundTask(withName: name, expirationHandler: expiration)
    }
    func end(_ identifier: UIBackgroundTaskIdentifier) { endBackgroundTask(identifier) }
}

/// One background task assertion that is ended exactly once, whether the work finishes or the system's expiry
/// handler runs first. The identifier is main-actor state.
@MainActor
final class BackgroundAssertion {
    private var identifier = UIBackgroundTaskIdentifier.invalid
    private let tasks: BackgroundTasking

    init(tasks: BackgroundTasking = UIApplication.shared) { self.tasks = tasks }

    /// Starts the assertion. `onExpire` runs when the system is about to end it; the assertion is then ended too.
    func begin(name: String, onExpire: @escaping @MainActor () -> Void) {
        identifier = tasks.begin(name: name) { [self] in
            onExpire()
            end()
        }
    }

    /// Runs `work` inside the assertion, which the caller ends. The expiry handler cancels the work and ends the
    /// assertion itself: Apple requires it to end there.
    func run<Result: Sendable>(_ name: String, _ work: @escaping @Sendable () async -> Result) async -> Result {
        let task = Task { await work() }
        begin(name: name) { task.cancel() }
        return await task.value
    }

    /// Ends the assertion if it is still running; a second call does nothing.
    func end() {
        guard identifier != .invalid else { return }
        let ended = identifier
        identifier = .invalid
        tasks.end(ended)
    }
}

/// Carries a value that is only read on the main actor across the delegate's isolation boundary.
private struct Unchecked<Value>: @unchecked Sendable {
    let value: Value
    init(_ value: Value) { self.value = value }
}
