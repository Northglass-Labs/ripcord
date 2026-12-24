import Foundation
import Observation
import RipcordCore
import RipcordKit

/// One request's screen: the countdown, the buttons and what happened after a tap.
@MainActor @Observable
final class RequestViewModel {
    typealias Answer = @Sendable (InboxItem, String, UInt64) async -> AnswerOutcome

    /// Seconds a signed answer may wait for the hub before the screen says that it takes long. Most take well under one.
    static let patience: UInt64 = 2

    let item: InboxItem
    private(set) var state: CardState
    private var pendingAnswer: Data?
    private(set) var isAnswering = false
    /// The answer tapped on this screen, while it is in flight: `approve` or `deny`.
    private var tapped: String?
    /// When this screen first saw that the answer in flight is signed and stored.
    private var keptSince: UInt64?
    /// The stored answer that a try on this screen left behind; nil when the record alone tells of one.
    private var kept: Sending?
    private var outcomeMessage: String?
    private let now: () -> UInt64
    private let answerWith: Answer
    private let biometry: BiometryKind
    /// Reads it again: the person may have refused Face ID for Ripcord since this screen opened.
    private let biometryNow: () -> BiometryKind
    private var answerIsPending = false

    init(
        item: InboxItem, now: @escaping () -> UInt64, answer: @escaping Answer,
        biometry: @autoclosure @escaping () -> BiometryKind = .current()
    ) {
        self.biometry = biometry()
        biometryNow = biometry
        self.item = item
        state = item.record.state
        pendingAnswer = item.record.pendingAnswer
        self.now = now
        answerWith = answer
        openingOutcome = outcome(now: now())?.text
    }

    var card: Card? { item.card }
    var isBlocked: Bool { state == .blocked }

    /// What the request screen shows. Every request gets a page: a record that is not blocked but whose stored card no
    /// longer parses (a stricter parser after an update) is `unreadable`, never a blank screen.
    enum Content: Equatable {
        case blocked
        case card(Card)
        case unreadable
    }

    var content: Content {
        if isBlocked { return .blocked }
        if let card { return .card(card) }
        return .unreadable
    }

    /// What a biometric card is signed with, in words; nil for other cards.
    private var signingMethod: String? {
        card?.auth == .biometric ? biometry.name : nil
    }

    /// `Approve with Face ID` (or whichever this iPhone has) for a biometric card, else `Approve`.
    /// VoiceOver says it; on screen the button says `Approve`, and `signingLine` says the rest for both answers.
    var approveTitle: String { signingMethod.map { "Approve with \($0)" } ?? "Approve" }
    var denyTitle: String { "Deny" }

    /// What both answers to a biometric card ask for, said once above them; nil for other cards. A refusal is signed with
    /// the same key as an approval, so being asked must not come as a surprise.
    var signingLine: String? {
        signingMethod.map { "Either answer needs \($0)" }
    }

    /// When this phone's answer was sent, for `Approved at 9:41`; nil for a request answered earlier or elsewhere.
    private(set) var answeredAt: UInt64?

    /// How the last answer given on this screen ended, for what the person feels; nil while it is on its way.
    enum Ending: Equatable {
        /// The hub has it.
        case landed
        /// The request was already decided, withdrawn or out of time.
        case tooLate
        /// It did not go out; the message says why.
        case failed
    }

    private(set) var ending: Ending?

    /// True once the hub has taken this phone's answer while the screen was open. Only then does the receipt burst: a
    /// request opened after it was decided shows its receipt without one.
    var hasLanded: Bool { ending == .landed }

    /// The outcome the screen opened with; see `announces`.
    @ObservationIgnored private var openingOutcome: String?

    /// An answer on its way to the hub. Nothing in it says, or looks as if, the hub had it.
    struct Sending: Equatable {
        enum Progress {
            /// Just tapped. Most answers take well under a second more.
            case quick
            /// It takes long, and the signed answer is known to be stored on this phone.
            case late
            /// The last try ended without the hub's word. The signed answer is stored and waits for the next one.
            case stopped
            /// The same as `late`, but the person has just tapped the other button. What was signed first goes out.
            case first
        }

        /// `approve` or `deny`.
        let action: String
        let progress: Progress

        var isLate: Bool { progress != .quick }
        private var word: String { action == "approve" ? "Approve" : "Deny" }

        var title: String {
            switch progress {
            case .quick: "Sending your answer: \(word)"
            case .late, .first: "Still sending: \(word)"
            case .stopped: "Not confirmed yet: \(word)"
            }
        }

        /// What is known, and what the person can do, once it takes long.
        var detail: String? {
            switch progress {
            case .quick: nil
            case .late:
                "The hub has not confirmed it yet. Your signed answer is kept on this iPhone. "
                    + "Keep Ripcord open until the hub has it."
            case .stopped:
                "The last try ended without the hub's confirmation. Your signed answer is kept on this iPhone. "
                    + "Try now, or open Ripcord again later."
            case .first:
                "You had already answered this request, so your last tap was not sent. "
                    + "The hub has not confirmed your first answer yet."
            }
        }
    }

    /// True until the hub has the answer, or until it is clear that it never will.
    var isSending: Bool { state == .answering || (state == .pending && isAnswering) }

    /// The answer on its way, if there is one: tapped here, or stored earlier and not yet confirmed.
    func sending(now: UInt64) -> Sending? {
        guard isSending else { return nil }
        if let tapped {
            let hasWaited = keptSince.map { now >= $0 + Self.patience } ?? false
            return Sending(action: tapped, progress: hasWaited ? .late : .quick)
        }
        return kept ?? Self.storedAction(pendingAnswer).map { Sending(action: $0, progress: .late) }
    }

    /// The line that replaces an approval's decision bar: what happened (`Approved at 9:41` for an answer sent from
    /// this screen), `Sending answer`, or `Expired` once the card has run out. Nil while a person can still decide, and
    /// for a notice.
    func outcome(now: UInt64) -> (meaning: Meaning, text: String)? {
        guard card?.kind == .approval else { return nil }
        // An answer in flight when the card runs out may still have reached the hub: only its own end says which.
        if state == .pending { return isExpired(now: now) && !isAnswering ? (.expired, Meaning.expired.word) : nil }
        guard let meaning = Meaning.outcome(state) else { return nil }
        if meaning == .approved || meaning == .denied, let at = answeredAt {
            let time = Date(timeIntervalSince1970: TimeInterval(at)).formatted(date: .omitted, time: .shortened)
            return (meaning, "\(meaning.word) at \(time)")
        }
        return (meaning, meaning.word)
    }

    /// What an outcome means for the request, in a sentence under it. The message of the answer that led to it says more,
    /// so it wins; one left from an earlier try ("you can try again") does not outlive the request.
    func outcomeDetail(_ meaning: Meaning) -> String? {
        if let outcomeMessage, state != .pending { return outcomeMessage }
        switch meaning {
        case .approved, .denied: return "Sent. The hub has your signed answer."
        case .expired: return "It ran out without a confirmed answer, which is never a yes. The computer has to ask again."
        case .withdrawn: return "It no longer needs an answer."
        case .answeredElsewhere: return "The hub already has an answer for this request."
        default: return nil
        }
    }

    /// The sentence that goes with whatever the decision bar shows now. At accessibility text sizes the bar has no room
    /// for it and the page shows it instead.
    func barDetail(now: UInt64) -> String? {
        if let sending = sending(now: now) { return sending.detail }
        if let outcome = outcome(now: now) { return outcomeDetail(outcome.meaning) }
        return card?.kind == .approval ? signingLine : nil
    }

    /// Whether VoiceOver announces this outcome: every outcome that comes while the screen is open (an answer, an
    /// expiry, a change found by a refresh), but not the one the screen opened with, which is already on screen;
    /// reopening a decided request does not say "Approved" again.
    func announces(_ text: String) -> Bool { text != openingOutcome }

    /// The hub's host for the details, or the stored address when it does not parse.
    var hubHost: String { URL(string: item.record.hub)?.host ?? item.record.hub }

    /// The symbol for the biometry a biometric approval will use; nil for other cards and without biometry.
    var biometrySymbol: String? {
        guard card?.auth == .biometric else { return nil }
        switch biometry {
        case .faceID: return "faceid"
        case .touchID: return "touchid"
        case .opticID: return "opticid"
        case .none: return nil
        }
    }

    /// True while an answer is being sent, and for good once the stored one turned out to be unreadable.
    var isDecisionLocked: Bool { isAnswering || answerIsPending }

    /// How long the card took to reach this phone, in plain words.
    var arrivalText: String {
        let delay = arrivalDelay
        guard delay >= 0 else { return "Arrived before its send time (the clocks differ)" }
        return "Arrived \(delay) \(delay == 1 ? "second" : "seconds") after it was sent"
    }

    /// Seconds from the card's `created_at` to the moment this phone stored it, as the hub's clock and the
    /// phone's clock see it.
    var arrivalDelay: Int64 { secondsBetween(item.record.receivedAt, card?.createdAt ?? item.record.receivedAt) }

    func countdownText(now: UInt64) -> String {
        Countdown.text(remaining: secondsBetween(item.record.expiresAt, now))
    }

    func isExpired(now: UInt64) -> Bool { now > item.record.expiresAt }

    /// Approve and Deny are offered only for a pending approval that has not expired and is not being answered.
    func canAnswer(now: UInt64) -> Bool {
        card?.kind == .approval && state == .pending && !isExpired(now: now) && !isAnswering
    }

    /// The first sentence of `message`, for the bar at the accessibility text sizes. The page says all of it there.
    var shortMessage: String? { message.map { $0.prefix { $0 != "." } + "." } }

    /// A line to show under the card: what happened, or what is still going on. Nil when there is nothing to say
    /// beyond the state word.
    var message: String? {
        if let outcomeMessage { return outcomeMessage }
        switch state {
        case .answeredElsewhere: return "Answered elsewhere"
        case .withdrawn: return "Withdrawn"
        case .expired: return "Expired"
        case .answering: return sending(now: now())?.title ?? "Sending your answer"
        default: return nil
        }
    }

    /// The action of a stored, signed answer; nil when there is none or it cannot be read.
    private static func storedAction(_ pendingAnswer: Data?) -> String? {
        guard let stored = pendingAnswer, let wire = try? DecisionWire.parse(stored),
            wire.actionID == "approve" || wire.actionID == "deny"
        else { return nil }
        return wire.actionID
    }

    /// Takes a newer record from the inbox (another phone answered, the sender cancelled, the card expired). While an
    /// answer is in flight the record only says how far that answer has come: that it is signed and stored, or that the
    /// hub has it because another try got there first.
    func adopt(_ record: CardRecord) {
        if isSending, record.state == .approved || record.state == .denied {
            land(record.state)
            return
        }
        if isAnswering {
            guard record.state == .answering, keptSince == nil else { return }
            pendingAnswer = record.pendingAnswer
            keptSince = now()
            return
        }
        // A copy read just before the hub took the answer, or before it was stored, must not bring back the wait or the
        // buttons.
        if hasLanded || state == .answering, StateWord.isOpen(record.state) { return }
        state = record.state
        pendingAnswer = record.pendingAnswer
        kept = nil
        outcomeMessage = nil
        answerIsPending = false
    }

    /// The hub has this phone's answer.
    private func land(_ decided: CardState) {
        answeredAt = now()
        outcomeMessage = nil
        state = decided
        ending = .landed
    }

    /// Sends the stored answer once more. It is the same signed answer, so the hub still takes only one.
    func tryAgain() async {
        guard !isAnswering, let action = sending(now: now())?.action else { return }
        await answer(action)
    }

    /// Signs and sends `action`. A second tap while one answer is in flight does nothing.
    func answer(_ action: String) async {
        guard !isAnswering else { return }
        isAnswering = true
        tapped = action
        keptSince = state == .answering ? now() : nil
        kept = nil
        ending = nil
        outcomeMessage = nil
        defer {
            isAnswering = false
            tapped = nil
        }
        let outcome = await answerWith(item, action, now())
        // Another try of the same stored answer got there first (see `adopt`): this one has nothing to add.
        guard !hasLanded else { return }
        switch outcome {
        case .sent:
            land(action == "approve" ? .approved : .denied)
        case .alreadyDecided:
            // Another phone, or this phone's earlier answer, decided first: not an error.
            state = .answeredElsewhere
            ending = .tooLate
        case .cancelled:
            state = .withdrawn
            ending = .tooLate
        case .expired:
            state = .expired
            ending = .tooLate
        case .expiredUnsent:
            // The stored answer was discarded when the card ran out: nothing will be sent for this request.
            state = .expired
            outcomeMessage = "The request expired before your answer could be confirmed. Nothing more will be sent."
            ending = .tooLate
        case .failed("cancelled"):
            // iOS paused the app before the hub had the answer. It goes out again when the app is back.
            keep(action, .late)
        case .failed(let code):
            fail(code, action: action)
        }
    }

    /// This phone holds a signed answer, so nothing is left to decide: that answer goes out, at this or a later try.
    private func keep(_ action: String, _ progress: Sending.Progress) {
        state = .answering
        kept = Sending(action: action, progress: progress)
    }

    /// An answer that did not get through: what the person is told, and whether the buttons come back.
    private func fail(_ code: String, action: String) {
        ending = .failed
        switch code {
        case "answer_pending":
            // The other answer was signed first, on the notification or on another screen.
            keep(action == "approve" ? "deny" : "approve", .first)
        case "pending_answer":
            answerIsPending = true
            // The record holds a stored answer that cannot be read, so it cannot be sent and trying again reads
            // the same bytes: only a new request from the sender helps.
            outcomeMessage = "This request holds an answer that cannot be read, so it cannot be sent. Ask the sender to send a new request."
        case "unavailable":
            // No answering is set up (no storage or no relay): nothing was signed and nothing can be sent.
            outcomeMessage = "Nothing was sent. This iPhone is not set up to answer requests."
        case _ where Self.nothingWasSigned.contains(code):
            // No signed answer exists, so nothing is kept and nothing will be sent again.
            outcomeMessage = isExpired(now: now())
                ? "Nothing was sent."
                : "Nothing was sent. The request is still open; you can try again." + (code == "signing" ? signingHint : "")
        default:
            keep(action, .stopped)
        }
    }

    /// What can be done when every critical answer fails; empty for any other card. Either Ripcord can't use Face ID (locked
    /// after several failed tries, not set up, or refused: iOS asks once), or the key is gone: iOS drops it when the face or
    /// finger it is bound to changes, and pairing again reuses the keys of a hub this phone still knows.
    private var signingHint: String {
        guard card?.auth == .biometric else { return "" }
        let usable = biometryNow()
        if usable == .none {
            return " \(usable.name) can't be used right now. Lock the iPhone, unlock it with the passcode and try again. If that doesn't help, check in the iPhone's Settings that it is set up and that Ripcord is allowed to use it."
        }
        let changed = usable == .touchID ? "added or removed a fingerprint" : "set up \(usable.name) again"
        return " If this keeps happening and you \(changed) since you paired, choose Leave this hub in Ripcord's Settings, then pair again."
    }

    /// Failure codes of an answer that stopped before a signed decision was stored (Face ID cancelled or failed,
    /// keys, a record that cannot be answered, storage). After any other failure one is stored.
    nonisolated private static let nothingWasSigned: Set<String> = [
        "signing", "keys", "not_answerable", "unknown_request", "storage",
    ]

    /// The failures after which this phone holds no answer it could still send.
    nonisolated static let nothingIsKept = nothingWasSigned.union(["pending_answer", "unavailable"])
}
