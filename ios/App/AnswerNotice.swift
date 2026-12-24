import Foundation
import RipcordKit
import UserNotifications

/// What a notification says about an answer when the request's screen is not there to show how it ended.
struct AnswerNotice: Equatable {
    enum Kind {
        /// All is as the person meant it. It waits in the list without lighting the screen.
        case done
        /// The answer is stored on this iPhone, and the hub has not confirmed it.
        case waiting
        /// The answer did not count, or none was sent. The person believes that they have answered, so it has to be
        /// noticed.
        case warning
    }

    let title: String
    let body: String
    let kind: Kind
    var isQuiet: Bool { kind == .done }

    private init(title: String, body: String, kind: Kind = .warning) {
        self.title = title
        self.body = body
        self.kind = kind
    }

    init(_ outcome: AnswerOutcome, action: String, title: String, time: String) {
        switch outcome {
        case .sent:
            self.init(
                title: "\(action == "approve" ? "Approved" : "Denied"): \(title)",
                body: "Sent at \(time). The hub has your signed answer.", kind: .done)
        case .cancelled:
            // The hub does not say which of the two it was.
            self.init(title: "No longer needed: \(title)", body: "It was withdrawn, or answered on the computer.", kind: .done)
        case .alreadyDecided:
            self.init(title: "Answered elsewhere: \(title)", body: "The hub already had another answer. Yours did not count.")
        case .expired, .expiredUnsent:
            self.init(
                title: "Expired: \(title)",
                body: "It ran out before the hub had your answer, which is never a yes. The computer has to ask again.")
        case .failed(let code) where RequestViewModel.nothingIsKept.contains(code):
            self.init(title: "Nothing was sent: \(title)", body: "This iPhone sent no answer. Open the request to see it.")
        case .failed("answer_pending"):
            self.init(
                title: "Already answered: \(title)",
                body: "Your earlier answer is still on its way, so this one was not sent. Open the request to see it.")
        case .failed:
            self = .stillSending(title: title)
        }
    }

    /// The answer is signed and stored, and the hub has not confirmed it. It does not say `Not sent`: the hub may have
    /// taken the answer, with only its reply lost, and the computer then goes ahead.
    static func stillSending(title: String) -> AnswerNotice {
        AnswerNotice(
            title: "Not confirmed yet: \(title)",
            body: "Your signed answer is kept on this iPhone. Open the request to send it again.", kind: .waiting)
    }

    /// What the person can see of the request while its answer is on its way.
    enum Place {
        /// Its screen, which says how far the answer is.
        case request
        /// Another part of Ripcord. The inbox shows that an answer is on its way, but not how one failed.
        case elsewhere
        /// Nothing: the phone is locked, or another app is open.
        case away
    }

    /// Runs `answer` and posts how it ended, unless the request's screen shows it. While that takes longer than `patience`,
    /// it first says that the answer is not out yet, as long as the app has time to say anything: iOS may pause it at any
    /// moment. `confirms` is false for an answer given on the request's screen, where nothing has to be said if all went
    /// well.
    @MainActor static func reporting(
        action: String, title: String, time: () -> String, patience: Duration = .seconds(8), confirms: Bool = true,
        place: @escaping @MainActor () -> Place = { .away }, isKept: @escaping @MainActor () -> Bool,
        post: @escaping @MainActor (AnswerNotice) async -> Void, answer: () async -> AnswerOutcome
    ) async -> AnswerOutcome {
        let late = Task { @MainActor () -> AnswerNotice? in
            let notice = stillSending(title: title)
            while true {
                do { try await Task.sleep(for: patience) } catch { return nil }
                guard isKept(), place() == .away else { continue }
                await post(notice)
                return notice
            }
        }
        let outcome = await answer()
        late.cancel()
        // Waited for, so that `Not confirmed yet` can never arrive after the result and replace it.
        let posted = await late.value
        let last = AnswerNotice(outcome, action: action, title: title, time: time())
        // Once a notice said that the answer waits, what became of it has to replace that.
        if last != posted, confirms || !last.isQuiet || posted != nil, place() != .request { await post(last) }
        return outcome
    }

    // MARK: As a notification

    /// Everything but a quiet notice stays for each request on its own.
    static func identifier(_ itemID: String) -> String { "answer/\(itemID)" }

    /// Whether a notification is one of these, and so not the request itself.
    static func isOne(_ identifier: String) -> Bool { identifier.hasPrefix(Self.identifier("")) }

    /// Whether the notification said only that the answer still waits for the hub.
    static func isWaiting(_ userInfo: [AnyHashable: Any]) -> Bool { userInfo["waiting"] as? Bool == true }

    /// Takes the notice about a request away once its screen is in sight: that says the same, and what came of it since.
    static func clear(_ itemID: String) {
        UNUserNotificationCenter.current().removeDeliveredNotifications(withIdentifiers: [identifier(itemID)])
    }

    /// Names the request the way a push does, so a tap on the notice opens it.
    static func routing(_ record: CardRecord) -> [AnyHashable: Any] {
        [
            "s": [
                "h": record.hub, "i": record.inboxID, "s": record.senderID, "r": record.requestID, "x": record.expiresAt,
            ] as [String: Any]
        ]
    }

    /// What the notification carries: the request, and whether the answer still waits for the hub (see `NotificationTray`).
    func userInfo(_ record: CardRecord) -> [AnyHashable: Any] {
        Self.routing(record).merging(["waiting": kind == .waiting]) { routing, _ in routing }
    }

    /// Answers `record` and reports in a notification what no screen shows.
    @MainActor static func reporting(
        _ record: CardRecord, title: String, action: String, archive: CardArchive?, confirms: Bool = true,
        place: @escaping @MainActor () -> Place = { .away }, answer: () async -> AnswerOutcome
    ) async -> AnswerOutcome {
        await reporting(
            action: action, title: title, time: { Date().formatted(date: .omitted, time: .shortened) },
            confirms: confirms, place: place,
            isKept: {
                let stored = try? archive?.record(
                    hub: record.hub, inboxID: record.inboxID, requestID: record.requestID)
                return stored?.state == .answering
            },
            post: { await $0.post(for: record) }, answer: answer)
    }

    private func post(for record: CardRecord) async {
        let center = UNUserNotificationCenter.current()
        let own = Self.identifier(record.itemID)
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = body
        content.threadIdentifier = record.inboxID
        content.userInfo = userInfo(record)
        content.interruptionLevel = isQuiet ? .passive : .active
        if !isQuiet { content.sound = .default }
        // One confirmation at a time is enough; what the person has to know stays, one for each request.
        if isQuiet { center.removeDeliveredNotifications(withIdentifiers: [own]) }
        try? await center.add(UNNotificationRequest(identifier: isQuiet ? "answered" : own, content: content, trigger: nil))
    }
}
