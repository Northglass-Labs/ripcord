import RipcordKit
import UserNotifications

/// Notification Center keeps every notification until someone clears it, so an approval answered long ago still looks as
/// if it waited.
enum NotificationTray {
    struct Delivered {
        let id: String
        let userInfo: [AnyHashable: Any]
    }

    /// The notifications of requests that need nobody any more: decided, withdrawn or out of time. One without a request
    /// this iPhone knows stays, and so do notices, blocked requests and answers on their way.
    static func finished(_ delivered: [Delivered], now: UInt64, record: (PushData) -> CardRecord?) -> [String] {
        delivered.filter {
            guard let push = try? PushData.parse($0.userInfo), let record = record(push) else { return false }
            if AnswerNotice.isOne($0.id) {
                // `Not confirmed yet` is over once the hub has the answer. Any other word on an answer is that it did not
                // count, which stays until somebody has seen it.
                return AnswerNotice.isWaiting($0.userInfo) && [.approved, .denied].contains(record.state)
            }
            return switch record.state {
            case .approved, .denied, .answeredElsewhere, .withdrawn, .expired: true
            case .pending: !record.isWaitingForAnswer(now: now)
            case .answering, .notice, .blocked: false
            }
        }.map(\.id)
    }

    /// Clears them. The archive says what became of a request; the notification only names it.
    static func tidy(_ archive: CardArchive, now: UInt64) async {
        let center = UNUserNotificationCenter.current()
        let delivered = await center.deliveredNotifications().map {
            Delivered(id: $0.request.identifier, userInfo: $0.request.content.userInfo)
        }
        let done = finished(delivered, now: now) {
            try? archive.record(hub: $0.hub, inboxID: $0.inboxID, requestID: $0.requestID)
        }
        if !done.isEmpty { center.removeDeliveredNotifications(withIdentifiers: done) }
    }
}
