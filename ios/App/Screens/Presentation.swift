import Foundation
import RipcordCore
import RipcordKit

/// The words the inbox uses for a card that is no longer waiting for a person.
enum StateWord {
    /// The state word for a record state; nil while the card is still open (pending or being answered).
    static func word(_ state: CardState) -> String? {
        switch state {
        case .pending, .answering: nil
        case .approved: "Approved"
        case .denied: "Denied"
        case .answeredElsewhere: "Answered elsewhere"
        case .withdrawn: "Withdrawn"
        case .expired: "Expired"
        case .notice: "Notice"
        case .blocked: "Blocked"
        }
    }

    /// The card states a person can still act on, or that are waiting for the hub.
    static func isOpen(_ state: CardState) -> Bool { state == .pending || state == .answering }
}

/// The live expiry countdown, as text.
enum Countdown {
    /// Past this many seconds (100 days) a countdown stops counting and says so.
    private static let cap: Int64 = 8_640_000

    /// `m:ss left`, `h:mm:ss left`, `N d H h left` for a day or more, `Expired` once past the expiry. At the expiry
    /// second itself the card is still answerable (`Answering` accepts `now <= expires_at`), so zero reads
    /// `0:00 left`.
    static func text(remaining: Int64) -> String {
        if remaining < 0 { return "Expired" }
        if remaining >= cap { return "More than 99 days left" }
        let days = remaining / 86_400, hours = (remaining % 86_400) / 3600
        let minutes = (remaining % 3600) / 60, seconds = remaining % 60
        if days > 0 { return "\(days) d \(hours) h left" }
        if hours > 0 { return String(format: "%d:%02d:%02d left", hours, minutes, seconds) }
        return String(format: "%d:%02d left", minutes, seconds)
    }

    /// The same without `left`, and without seconds from an hour on: `4:32`, `1:02`, `2 d`, `99+ d`.
    static func short(remaining: Int64) -> String {
        if remaining < 0 { return "Expired" }
        if remaining >= cap { return "99+ d" }
        if remaining >= 86_400 { return "\(remaining / 86_400) d" }
        if remaining >= 3600 { return String(format: "%d:%02d", remaining / 3600, (remaining % 3600) / 60) }
        return String(format: "%d:%02d", remaining / 60, remaining % 60)
    }

    /// For VoiceOver: `4 minutes, 32 seconds`, `2 days, 3 hours`.
    static func spoken(remaining: Int64) -> String {
        if remaining < 0 { return "Expired" }
        if remaining >= cap { return "More than 99 days" }
        return Duration.seconds(remaining).formatted(
            .units(allowed: [.days, .hours, .minutes, .seconds], width: .wide))
    }

    /// True in the last minute, until the expiry second has passed.
    static func isUrgent(remaining: Int64) -> Bool { remaining >= 0 && remaining < 60 }
}

/// What the inbox shows for one record. A blocked record carries no card content, only the blocked text.
struct RowPresentation {
    /// The text a blocked request shows everywhere.
    static let blockedTitle = "Ripcord blocked an unverified request"

    let title: String
    let sender: String?
    let severity: Meaning?
    /// A word for a card that is no longer open; nil while it is open.
    let stateWord: String?
    let isOpen: Bool

    init(_ item: InboxItem) {
        let state = item.record.state
        isOpen = StateWord.isOpen(state)
        stateWord = state == .answering ? "Sending answer" : StateWord.word(state)
        if state == .blocked {
            title = Self.blockedTitle
            sender = nil
            severity = nil
        } else {
            title = item.card.map { VisibleText.line($0.title) } ?? "Request"
            sender = item.senderName
            severity = item.card.map { Meaning.severity($0.severity) }
        }
    }
}

/// Why a request was blocked, in plain words for its inbox row. The archive keeps a short code (`bad_signature`),
/// which the request's Details show as it is; nothing here comes from the request itself.
enum BlockedReason {
    static func words(_ code: String?) -> String {
        switch code {
        case "unknown_sender": "Sender not paired with this iPhone"
        case "bad_signature": "Signature did not check out"
        case "decrypt_failed": "Could not be decrypted"
        case "sender_mismatch", "envelope_mismatch", "kind_mismatch": "Details did not match"
        case "malformed_frame": "Damaged on the way"
        case "invalid_card": "Not a valid request"
        case "expired": "Expired before it arrived"
        case "unsupported_version": "Made for a version Ripcord cannot read"
        default: "Failed a check"
        }
    }
}

/// One day of history under one heading.
struct HistoryGroup {
    let title: String
    let items: [InboxItem]
}

/// Groups history by the day a request arrived, newest first: `Today`, `Yesterday`, then the date.
enum HistoryGroups {
    static func group(_ items: [InboxItem], now: Date, calendar: Calendar) -> [HistoryGroup] {
        let byDay = Dictionary(grouping: items) {
            calendar.startOfDay(for: Date(timeIntervalSince1970: TimeInterval($0.record.receivedAt)))
        }
        let today = calendar.startOfDay(for: now)
        let yesterday = calendar.date(byAdding: .day, value: -1, to: today)
        return byDay.keys.sorted(by: >).map { day in
            let title: String
            if day == today {
                title = "Today"
            } else if day == yesterday {
                title = "Yesterday"
            } else {
                title = day.formatted(
                    Date.FormatStyle(calendar: calendar, timeZone: calendar.timeZone).weekday(.wide).month(.wide).day())
            }
            let sorted = byDay[day, default: []].sorted {
                ($0.record.receivedAt, $0.record.requestID) > ($1.record.receivedAt, $1.record.requestID)
            }
            return HistoryGroup(title: title, items: sorted)
        }
    }
}

/// How long ago a request arrived, in plain words.
enum Age {
    static func text(receivedAt: UInt64, now: UInt64) -> String {
        let seconds = now > receivedAt ? now - receivedAt : 0
        if seconds < 60 { return "Just now" }
        if seconds < 3_600 { return "\(seconds / 60) min ago" }
        if seconds < 86_400 { return "\(seconds / 3_600) h ago" }
        if seconds < 2 * 86_400 { return "Yesterday" }
        return Date(timeIntervalSince1970: TimeInterval(receivedAt)).formatted(.dateTime.month(.abbreviated).day())
    }
}
