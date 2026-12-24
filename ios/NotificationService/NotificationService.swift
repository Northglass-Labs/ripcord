import Foundation
import RipcordKit
import UserNotifications
import os

/// The notification service extension: a thin wrapper over `NotificationOpener.open`. Failure is closed; whatever
/// goes wrong, the user sees only `Ripcord blocked an unverified request`, never card content. Nothing from a
/// card, token or key is logged.
final class NotificationService: UNNotificationServiceExtension, @unchecked Sendable {
    private let delivery = OSAllocatedUnfairLock<Delivery?>(initialState: nil)

    override func didReceive(
        _ request: UNNotificationRequest, withContentHandler contentHandler: @escaping (UNNotificationContent) -> Void
    ) {
        let delivery = Delivery(handler: contentHandler)
        self.delivery.withLock { $0 = delivery }
        let userInfo = Unchecked(request.content.userInfo)
        let base = Unchecked(request.content)
        let task = Task {
            let content: UNNotificationContent
            do {
                let context = try RipcordEnvironment.makePhoneContext(bundle: .main) { nil }
                let outcome = await NotificationOpener(context: context).open(
                    userInfo.value, now: UInt64(Date().timeIntervalSince1970))
                switch outcome {
                case .card(let text, _), .blocked(let text, _):
                    content = Self.content(from: base.value, text: text)
                }
            } catch {
                content = Self.blockedContent()
            }
            delivery.deliver(content)
        }
        delivery.cancelOnExpiry(task)
    }

    override func serviceExtensionTimeWillExpire() {
        let delivery = self.delivery.withLock { $0 }
        delivery?.expire(Self.blockedContent())
    }

    private static func content(from base: UNNotificationContent, text: NotificationText) -> UNNotificationContent {
        let content = (base.mutableCopy() as? UNMutableNotificationContent) ?? UNMutableNotificationContent()
        content.title = text.title
        content.subtitle = text.subtitle
        content.body = text.body
        content.categoryIdentifier = text.category ?? ""
        content.threadIdentifier = text.threadID
        content.sound = text.sound ? .default : nil
        content.interruptionLevel =
            switch text.level {
            case .passive: .passive
            case .active: .active
            case .timeSensitive: .timeSensitive
            }
        content.relevanceScore = text.relevance
        content.badge = text.badge.map(NSNumber.init(value:))
        return content
    }

    /// The text of a failed or unfinished open: no card content, no category.
    static func blockedContent() -> UNNotificationContent {
        let content = UNMutableNotificationContent()
        content.title = "Ripcord blocked an unverified request"
        content.body = "Open Ripcord to see why."
        return content
    }
}

/// Hands the content to the system exactly once, whether the open finishes or the time expires first.
private final class Delivery: @unchecked Sendable {
    private let handler: (UNNotificationContent) -> Void
    private let state = OSAllocatedUnfairLock<(done: Bool, task: Task<Void, Never>?)>(initialState: (false, nil))

    init(handler: @escaping (UNNotificationContent) -> Void) { self.handler = handler }

    func cancelOnExpiry(_ task: Task<Void, Never>) { state.withLock { $0.task = task } }

    func deliver(_ content: UNNotificationContent) {
        let first = state.withLock { state -> Bool in
            defer { state.done = true }
            return !state.done
        }
        if first { handler(content) }
    }

    func expire(_ content: UNNotificationContent) {
        state.withLock { $0.task }?.cancel()
        deliver(content)
    }
}

/// Carries a value the compiler cannot prove Sendable into the open task; it is read once and not shared.
private struct Unchecked<Value>: @unchecked Sendable {
    let value: Value
    init(_ value: Value) { self.value = value }
}
