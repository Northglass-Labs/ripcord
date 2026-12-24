import Foundation
import RipcordCore
import RipcordKit
import Testing
import UserNotifications

@testable import Ripcord

private let now: UInt64 = 1_795_581_172

private func item(_ id: String, state: CardState = .approved, receivedAt: UInt64, expiresAt: UInt64? = nil) -> InboxItem {
    let record = CardRecord(
        hub: "https://hub.example.net", inboxID: "inbox", senderID: "sender", requestID: id, cardBytes: nil,
        state: state, pendingAnswer: nil, receivedAt: receivedAt, expiresAt: expiresAt ?? receivedAt + 300,
        blockedReason: nil)
    return InboxItem(id: "hub/inbox/\(id)", record: record, card: nil, senderName: "studio mac")
}

private var utc: Calendar {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = TimeZone(identifier: "UTC")!
    return calendar
}

/// Noon UTC on the reference day, so offsets of hours stay inside one calendar day.
private let noon: Date = {
    let start = utc.startOfDay(for: Date(timeIntervalSince1970: TimeInterval(now)))
    return start.addingTimeInterval(12 * 3600)
}()

private func at(_ secondsAgo: UInt64) -> UInt64 { UInt64(noon.timeIntervalSince1970) - secondsAgo }

@Test func history_groups_today_yesterday_then_dates() {
    let items = [
        item("a", receivedAt: at(3_600)), item("b", receivedAt: at(25 * 3_600)), item("c", receivedAt: at(3 * 86_400)),
    ]
    let groups = HistoryGroups.group(items, now: noon, calendar: utc)
    let threeDays = noon.addingTimeInterval(-3 * 86_400).formatted(
        Date.FormatStyle(calendar: utc, timeZone: utc.timeZone).weekday(.wide).month(.wide).day())
    #expect(groups.map(\.title) == ["Today", "Yesterday", threeDays])
    #expect(groups.map { $0.items.map(\.record.requestID) } == [["a"], ["b"], ["c"]])
}

@Test func history_groups_cover_thirty_days() {
    let items = (0..<200).map { i in
        item("r\(i)", receivedAt: at(UInt64(i % 30) * 86_400 + UInt64(i / 30) * 60))
    }
    let groups = HistoryGroups.group(items, now: noon, calendar: utc)
    #expect(groups.count == 30)
    #expect(groups.reduce(0) { $0 + $1.items.count } == 200)
    for group in groups {
        let times = group.items.map(\.record.receivedAt)
        #expect(times == times.sorted(by: >))
    }
}

@Test func age_reads_in_plain_words() {
    #expect(Age.text(receivedAt: 1_000, now: 1_030) == "Just now")
    #expect(Age.text(receivedAt: 1_000, now: 1_000 + 120) == "2 min ago")
    #expect(Age.text(receivedAt: 1_000, now: 1_000 + 7_200) == "2 h ago")
    #expect(Age.text(receivedAt: 1_000, now: 1_000 + 86_400 + 5) == "Yesterday")
}

@Test func notification_status_maps_authorization() {
    #expect(NotificationStatus.from(.authorized) == .allowed)
    #expect(NotificationStatus.from(.provisional) == .allowed)
    #expect(NotificationStatus.from(.denied) == .off)
    #expect(NotificationStatus.from(.notDetermined) == .notAsked)
}

@MainActor @Test func refresh_reports_the_waiting_count() async {
    let loaded = [
        item("live", state: .pending, receivedAt: now, expiresAt: now + 60),
        item("late", state: .pending, receivedAt: now - 500, expiresAt: now - 1),
        item("done", state: .approved, receivedAt: now - 900),
    ]
    let reported = Box()
    let model = InboxViewModel(load: { loaded }, now: { now }, onWaitingCount: { reported.value = $0 })
    await model.refresh()
    #expect(reported.value == 1)
}

@MainActor private final class Box { var value = -1 }

#if DEBUG
    @MainActor @Test func fixture_model_reports_notification_status_from_the_scenario() async {
        let off = AppModel(fixture: .notificationsOff)
        #expect(off.notificationStatus == .off)
        let mixed = AppModel(fixture: .inboxMixed)
        #expect(mixed.notificationStatus == .allowed)
    }
#endif

@Test func blocked_rows_say_why_in_plain_words() {
    // Every reason the inbox or the notification service extension stores with a blocked record.
    let stored = [
        "unknown_sender", "bad_signature", "decrypt_failed", "sender_mismatch", "envelope_mismatch", "kind_mismatch",
        "malformed_frame", "invalid_card", "invalid", "expired", "unsupported_version",
    ]
    for code in stored {
        let words = BlockedReason.words(code)
        #expect(!words.contains("_") && !words.isEmpty, "\(code) reads as \(words)")
    }
    #expect(BlockedReason.words("bad_signature") == "Signature did not check out")
    #expect(BlockedReason.words("unknown_sender") == "Sender not paired with this iPhone")
    // A code a later version adds, or none at all, still reads as words.
    #expect(BlockedReason.words("from_a_later_version") == "Failed a check")
    #expect(BlockedReason.words(nil) == "Failed a check")
}

@Test @MainActor func waiting_card_speaks_the_time_left() {
    #expect(WaitingCard.timeLeft(now + 272, now: now) == "4 minutes, 32 seconds")
    #expect(WaitingCard.timeLeft(now + 40, now: now) == "Expiring, 40 seconds")
}
