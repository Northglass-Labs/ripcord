import Foundation
import RipcordCore

/// The `s` object of a push (SPEC section 8.6): `{h, i, s, r, x}` and, when `e.length + c.length` is at most 3200,
/// `e` and `c`. Everything in it is unverified until the card opens against the stored hub, inbox and sender.
public struct PushData: Sendable {
    /// `h`: the canonical hub URL.
    public let hub: String
    /// `i`: the inbox ID.
    public let inboxID: String
    /// `s`: the sender ID.
    public let senderID: String
    /// `r`: the request ID.
    public let requestID: String
    /// `x`: the request's `expires_at`, Unix seconds.
    public let expiresAt: UInt64
    /// `e`: the HPKE `enc`, or nil when the push left the envelope out and it is fetched with H9.
    public let enc: Data?
    /// `c`: the HPKE ciphertext, or nil with `enc`.
    public let ct: Data?

    /// Reads `userInfo["s"]`. Strict about what it uses: IDs are valid IDs, `h` is a canonical hub URL, `x` is an
    /// exact non-negative integer, `e` and `c` are strict base64url and both present or both absent. Unknown keys
    /// are ignored. Anything else throws `.malformed("s")`.
    public static func parse(_ userInfo: [AnyHashable: Any]) throws -> PushData {
        guard let s = userInfo["s"] as? [String: Any],
            let hub = s["h"] as? String, isCanonicalHubURL(hub),
            let inboxID = s["i"] as? String, isValidID(inboxID),
            let senderID = s["s"] as? String, isValidID(senderID),
            let requestID = s["r"] as? String, isValidID(requestID),
            let expiresAt = exactInteger(s["x"])
        else { throw RipcordError.malformed("s") }
        var enc: Data?, ct: Data?
        switch (s["e"], s["c"]) {
        case (nil, nil):
            break
        case (let e as String, let c as String):
            guard let e = try? Base64URL.decode(e), let c = try? Base64URL.decode(c) else {
                throw RipcordError.malformed("s")
            }
            enc = e
            ct = c
        default:
            throw RipcordError.malformed("s")
        }
        return PushData(
            hub: hub, inboxID: inboxID, senderID: senderID, requestID: requestID, expiresAt: expiresAt, enc: enc,
            ct: ct)
    }

    /// A non-boolean number with no fraction that a double holds exactly, below 2^53.
    private static func exactInteger(_ value: Any?) -> UInt64? {
        guard let number = value as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID() else { return nil }
        let double = number.doubleValue
        guard double >= 0, double < 9_007_199_254_740_992, double == double.rounded() else { return nil }
        return number.uint64Value
    }
}

/// What the notification shows. The extension maps it onto `UNMutableNotificationContent`.
public struct NotificationText: Equatable, Sendable {
    /// The card's title, or `Ripcord blocked an unverified request`.
    public let title: String
    /// The sender's name, led by the severity word for `warning` and `critical` ("Critical · studio mac");
    /// empty when blocked.
    public let subtitle: String
    /// The card's body, then up to four fields as `Key: value` lines; for a blocked push, only
    /// `Open Ripcord to see why.`.
    public let body: String
    /// The notification category (SPEC section 5.3); nil when blocked.
    public let category: String?
    /// The inbox ID, so the notification centre groups by inbox; empty when blocked.
    public let threadID: String
    /// True only for a verified card that is still open or a warning or critical notice: it plays the default sound.
    /// Blocked, unverified and generic content stays silent, so a sound always means a request that checked out; a
    /// settled approval and an info notice are silent too.
    public let sound: Bool
    /// How the notification interrupts; the extension maps it onto `UNNotificationInterruptionLevel`.
    public let level: Level
    /// How the system ranks this notification (0...1): critical 1.0, warning 0.75, info 0.25. A blocked push gets
    /// 0.25, the same as info.
    public let relevance: Double
    /// The app icon badge: the number of requests waiting for an answer, counted after this one is stored; nil
    /// (leave the badge alone) when blocked.
    public let badge: Int?

    /// An open approval is Time Sensitive, so a Focus that allows Time Sensitive notifications lets it through. An
    /// info notice is passive. Everything else, including a blocked push, keeps the system's default, active.
    public enum Level: Equatable, Sendable {
        case passive, active, timeSensitive
    }
}

/// What opening a push produced.
public enum NotificationOutcome: Equatable, Sendable {
    /// The card opened and verified; the record is the one in the archive.
    case card(NotificationText, CardRecord)
    /// The push failed a check. The text carries nothing from the push or the card; `reason` is a short stable
    /// name, also kept in the archive record when the push named a request.
    case blocked(NotificationText, reason: String)
}

/// The logic of the Notification Service Extension: turns a push into verified notification content and records
/// the card (or the blocked request) in the archive. Failure is closed: any failed check yields only the blocked
/// text, and nothing about the card or the push appears in it.
public struct NotificationOpener: Sendable {
    private let context: PhoneContext
    var contextForTests: PhoneContext { context }

    /// An opener over the phone's stores.
    public init(context: PhoneContext) { self.context = context }

    private static let blockedText = NotificationText(
        title: "Ripcord blocked an unverified request", subtitle: "", body: "Open Ripcord to see why.", category: nil,
        threadID: "", sound: false, level: .active, relevance: 0.25, badge: nil)

    /// The notification categories the app registers at launch (SPEC section 5.3). Options are the names
    /// `authenticationRequired`, `destructive` and `foreground`; the app maps them to `UNNotificationActionOptions`.
    public static let categories: [(id: String, actions: [(id: String, title: String, options: [String])])] = [
        (
            "RIPCORD_APPROVE_UNLOCK",
            [
                ("approve", "Approve", ["authenticationRequired"]),
                ("deny", "Deny", ["authenticationRequired", "destructive"]),
            ]
        ),
        (
            "RIPCORD_APPROVE_BIOMETRIC",
            [
                ("review", "Review", ["foreground"]),
                ("deny", "Deny", ["foreground", "destructive"]),
            ]
        ),
        ("RIPCORD_NOTICE", []),
    ]

    /// Opens a push. The envelope comes from the push or, when the push left it out, from H9 with a 10 second
    /// timeout (a differing `request_id`, `sender_id` or `expires_at` blocks). Writes the record to the archive
    /// when the card opens or fails verification, never replacing one that exists (then the existing record is
    /// returned with the verified text; if it is settled, or still waiting at or past its expiry, the text carries no
    /// category and no sound, and if it is blocked the outcome is the blocked text). A push that cannot be read, names
    /// no paired hub or inbox, or fails only for a transient or local reason (`fetch_failed`, `no_token`,
    /// `keys_unavailable`) leaves no record, so the next `Inbox.refresh` ingests the request.
    public func open(_ userInfo: [AnyHashable: Any], now: UInt64) async -> NotificationOutcome {
        let push: PushData
        do { push = try PushData.parse(userInfo) } catch { return blocked("bad_push") }
        // Only a verification failure leaves a blocked record. A transient or local failure (no network, no token,
        // no keys) or a push for an inbox this phone does not have writes nothing, so `Inbox.refresh` can still
        // ingest a legitimate request later.
        func block(_ reason: String, record keep: Bool = false) -> NotificationOutcome {
            guard keep else { return blocked(reason) }
            let record = blockedRecord(
                hub: push.hub, inboxID: push.inboxID, senderID: push.senderID, requestID: push.requestID,
                reason: reason, now: now)
            _ = try? context.archive.create(record)
            return blocked(reason)
        }

        let state = (try? context.state.load()) ?? AppState()
        guard state.hubs.contains(where: { $0.hub == push.hub }) else { return block("unknown_hub") }
        guard state.hubs.contains(where: { $0.hub == push.hub && $0.inboxID == push.inboxID }) else {
            return block("unknown_inbox")
        }
        guard
            let sender = state.senders.first(where: {
                $0.hub == push.hub && $0.inboxID == push.inboxID && $0.senderID == push.senderID
            })
        else { return block("unknown_sender", record: true) }
        guard let handles = try? context.secrets.read(SecretName.hubKeys(push.hub)),
            let decryptor = try? context.keys.restoreDecryptor(handles: handles)
        else { return block("keys_unavailable") }

        var enc = push.enc, ct = push.ct
        var fetchedKind: CardKind?
        if enc == nil || ct == nil {
            guard let access = try? context.access(hub: push.hub, inboxID: push.inboxID) else {
                return block("no_token")
            }
            let stored: StoredRequest
            do {
                stored = try await access.client.request(
                    inboxID: push.inboxID, requestID: push.requestID, deviceToken: access.token, timeout: 10)
            } catch NetError.badResponse("request_id") {
                return block("envelope_mismatch", record: true)  // H9 answered for another request
            } catch {
                return block("fetch_failed")
            }
            guard stored.meta.requestID == push.requestID else { return block("envelope_mismatch", record: true) }
            guard stored.meta.senderID == push.senderID else { return block("sender_mismatch", record: true) }
            guard stored.meta.expiresAt == push.expiresAt else { return block("envelope_mismatch", record: true) }
            enc = stored.enc
            ct = stored.ct
            fetchedKind = stored.meta.kind
        }
        guard let enc, let ct else { return block("bad_push") }

        let opened: OpenedCard
        do {
            opened = try openRequest(
                decryptor: decryptor, sender: sender, requestID: push.requestID, expiresAt: push.expiresAt, enc: enc, ct: ct,
                now: now)
        } catch {
            return block(reasonName(error), record: true)
        }
        if let fetchedKind, fetchedKind != opened.card.kind { return block("kind_mismatch", record: true) }
        guard let category = Self.category(opened.card) else { return block("invalid_card", record: true) }

        var record = openedRecord(opened, sender: sender, requestID: push.requestID, now: now)
        if (try? context.archive.create(record)) == false {
            // The app got there first; its record stands (it may already be answered, or have been blocked).
            if let existing = try? context.archive.record(
                hub: push.hub, inboxID: push.inboxID, requestID: push.requestID)
            {
                record = existing
            }
        }
        if record.state == .blocked { return blocked(record.blockedReason ?? "blocked") }
        // A request this phone has already answered, or that has ended, offers no actions and makes no sound; so does
        // one still waiting whose expiry has come, because no answer could arrive in time.
        let settled = Self.isSettled(record.state) || (record.state == .pending && record.expiresAt <= now)
        let level = Self.level(opened.card, settled: settled)
        return .card(
            NotificationText(
                title: Self.title(opened.card), subtitle: Self.subtitle(opened.card, sender: sender),
                body: Self.body(opened.card), category: settled ? nil : category, threadID: push.inboxID,
                sound: !settled && level != .passive, level: level, relevance: Self.relevance(opened.card),
                badge: try? context.archive.waitingCount(now: now)),
            record)
    }

    /// The interruption level: an approval still open is Time Sensitive, a settled one keeps the default; an info
    /// notice is passive, a warning or critical notice keeps the default.
    public static func level(_ card: Card, settled: Bool) -> NotificationText.Level {
        switch card.kind {
        case .approval: settled ? .active : .timeSensitive
        case .notice: card.severity == .info ? .passive : .active
        }
    }

    private func blocked(_ reason: String) -> NotificationOutcome { .blocked(Self.blockedText, reason: reason) }

    /// True for a request the phone has answered or that has ended. A notice has nothing to answer, so it is never
    /// settled.
    static func isSettled(_ state: CardState) -> Bool {
        switch state {
        case .answering, .approved, .denied, .answeredElsewhere, .withdrawn, .expired: true
        case .pending, .notice, .blocked: false
        }
    }

    private static func category(_ card: Card) -> String? {
        switch (card.kind, card.auth) {
        case (.notice, _): return "RIPCORD_NOTICE"
        case (.approval, .unlock): return "RIPCORD_APPROVE_UNLOCK"
        case (.approval, .biometric): return "RIPCORD_APPROVE_BIOMETRIC"
        case (.approval, .none): return nil
        }
    }

    /// The subtitle: the sender's name, led by the severity word for `warning` and `critical`.
    public static func subtitle(_ card: Card, sender: SenderRecord) -> String {
        let name = displayName(sender.name)
        switch card.severity {
        case .info: return name
        case .warning: return "Warning · " + name
        case .critical: return "Critical · " + name
        }
    }

    private static func relevance(_ card: Card) -> Double {
        switch card.severity {
        case .critical: return 1.0
        case .warning: return 0.75
        case .info: return 0.25
        }
    }

    /// The card's title with hidden characters shown (SPEC section 5.2).
    public static func title(_ card: Card) -> String { VisibleText.line(card.title) }

    /// The card's body, then up to four fields as `Key: value` lines, with hidden characters shown.
    public static func body(_ card: Card) -> String {
        let shown = VisibleText(card)
        var lines: [String] = []
        if let body = shown.body, !body.isEmpty { lines.append(body) }
        lines += shown.fields.prefix(4).map { "\($0.k): \($0.v)" }
        return lines.joined(separator: "\n")
    }
}
