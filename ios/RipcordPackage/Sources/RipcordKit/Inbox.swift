import Foundation
import RipcordCore

/// The time source of `Inbox` and `Answering`, injectable so tests run retries and expiry in milliseconds.
public struct Timing: Sendable {
    /// The current time, Unix seconds.
    public var now: @Sendable () -> UInt64
    /// Waits this many seconds; throws `CancellationError` when the task is cancelled.
    public var sleep: @Sendable (Double) async throws -> Void

    /// Bundles a clock and a sleep.
    public init(now: @escaping @Sendable () -> UInt64, sleep: @escaping @Sendable (Double) async throws -> Void) {
        self.now = now
        self.sleep = sleep
    }

    /// The system clock and `Task.sleep`.
    public static let system = Timing(
        now: { UInt64(Date().timeIntervalSince1970) },
        sleep: { try await Task.sleep(for: .seconds($0)) })
}

/// `later - earlier` in seconds as a signed number that never traps: both come from a clock or from the hub, and a
/// hub value above `Int64.max` must not crash the app. A difference too large for `Int64` saturates.
public func secondsBetween(_ later: UInt64, _ earlier: UInt64) -> Int64 {
    later >= earlier ? Int64(clamping: later - earlier) : -Int64(clamping: earlier - later)
}

/// One row of the inbox: a card record with what the screens need.
public struct InboxItem: Identifiable, Sendable {
    /// Stable across refreshes: hub, inbox and request.
    public let id: String
    /// The stored record.
    public let record: CardRecord
    /// The parsed card; nil for a blocked record.
    public let card: Card?
    /// The sender's cleaned name, or `Unknown sender`.
    public let senderName: String

    /// Creates an item.
    public init(id: String, record: CardRecord, card: Card?, senderName: String) {
        self.id = id
        self.record = record
        self.card = card
        self.senderName = senderName
    }
}

/// What a hub call needs: the hub's record, a client and the device token.
struct HubAccess: Sendable {
    let record: HubRecord
    let client: HubClient
    let token: String
}

extension PhoneContext {
    /// The access for one inbox, or nil when the phone has no record or token for it.
    func access(hub: String, inboxID: String) throws -> HubAccess? {
        guard let record = try state.load().hubs.first(where: { $0.hub == hub && $0.inboxID == inboxID }),
            let token = try secrets.read(SecretName.hubToken(hub))
        else { return nil }
        return HubAccess(
            record: record, client: try HubClient(url: hub, session: session),
            token: String(decoding: token, as: UTF8.self))
    }
}

/// The card states a person can still act on, or that are waiting for the hub.
private let open: Set<CardState> = [.pending, .answering]

/// A short, stable name for why a card failed a check of SPEC section 6.2. No content, keys or tokens.
func reasonName(_ error: Error) -> String {
    switch error as? RipcordError {
    case .decryptFailed: return "decrypt_failed"
    case .badSignature: return "bad_signature"
    case .malformed: return "malformed_frame"
    case .envelopeMismatch: return "envelope_mismatch"
    case .expired: return "expired"
    case .invalidCard: return "invalid_card"
    case .unsupportedVersion: return "unsupported_version"
    default: return "invalid"
    }
}

/// Opens one envelope the way SPEC section 6.2 says, for the sender the inbox trusts: the hub's `dk_kem`, the
/// sender's `spk` and the context (inbox, sender, request, expiry) the receiver rebuilds itself. Shared by `Inbox`
/// and `NotificationOpener`, so the two can never open a card differently.
func openRequest(
    decryptor: CardDecryptor, sender: SenderRecord, requestID: String, expiresAt: UInt64, enc: Data, ct: Data, now: UInt64
) throws -> OpenedCard {
    try openCard(
        decryptor: decryptor, sender: try SigningPublicKey(sec1: sender.spk),
        context: CardContext(
            inboxID: sender.inboxID, senderID: sender.senderID, requestID: requestID, expiresAt: expiresAt),
        enc: enc, ct: ct, now: now)
}

/// The record for a card that opened: a notice is `notice`, an approval `pending`.
func openedRecord(_ opened: OpenedCard, sender: SenderRecord, requestID: String, now: UInt64) -> CardRecord {
    CardRecord(
        hub: sender.hub, inboxID: sender.inboxID, senderID: sender.senderID, requestID: requestID,
        cardBytes: opened.bytes, state: opened.card.kind == .notice ? .notice : .pending, pendingAnswer: nil,
        receivedAt: now, expiresAt: opened.card.expiresAt, blockedReason: nil)
}

/// The record for a request that failed a check. It keeps no card and, because the hub's or push's `expires_at` is
/// unverified, expires now, so that it is purged seven days from now.
func blockedRecord(
    hub: String, inboxID: String, senderID: String, requestID: String, reason: String, now: UInt64
) -> CardRecord {
    CardRecord(
        hub: hub, inboxID: inboxID, senderID: senderID, requestID: requestID, cardBytes: nil, state: .blocked,
        pendingAnswer: nil, receivedAt: now, expiresAt: now, blockedReason: reason)
}

/// The phone's list of cards. It asks every paired hub what is pending, opens new requests with the keys and
/// the trusted sender for that inbox, and keeps the archive (including records the notification extension
/// wrote) up to date.
public actor Inbox {
    private let context: PhoneContext
    private let timing: Timing

    /// An inbox over `context`; `timing` is the clock (tests inject their own).
    public init(context: PhoneContext, timing: Timing = .system) {
        self.context = context
        self.timing = timing
    }

    /// `refresh(now:)` with the clock's time.
    public func refresh() async -> [InboxItem] { await refresh(now: timing.now()) }

    /// Refreshes every hub (H8, then H9 and `openCard` for each new request), settles records that left the
    /// pending list, derives expiry, purges old records and returns the items: pending first, then history,
    /// each newest first. A hub that cannot be reached leaves its records as they were.
    public func refresh(now: UInt64) async -> [InboxItem] {
        let state = (try? context.state.load()) ?? AppState()
        for hub in state.hubs {
            if Task.isCancelled { break }
            await refresh(hub: hub, senders: state.senders, now: now)
        }
        expire(now: now)
        try? context.archive.purge(now: now)
        return items(senders: state.senders)
    }

    /// The stored items as they are now, in `refresh`'s order, without asking any hub: what earlier refreshes and the
    /// notification service extension stored. A tapped notification's request shows from here at once, and
    /// `refresh` then brings what the hubs say. It runs while a refresh waits on the network.
    public func stored() -> [InboxItem] {
        items(senders: ((try? context.state.load()) ?? AppState()).senders)
    }

    // MARK: One hub

    private func refresh(hub record: HubRecord, senders: [SenderRecord], now: UInt64) async {
        guard let access = try? context.access(hub: record.hub, inboxID: record.inboxID) else { return }
        let metas: [RequestMeta]
        do {
            metas = try await access.client.pending(inboxID: record.inboxID, deviceToken: access.token)
        } catch {
            return
        }
        let listed = Set(metas.map(\.requestID))
        let known = (try? context.archive.all()) ?? []
        for meta in metas where meta.state == "pending" {
            if Task.isCancelled { return }
            let exists = known.contains {
                $0.hub == record.hub && $0.inboxID == record.inboxID && $0.requestID == meta.requestID
            }
            if !exists { await ingest(meta, access: access, senders: senders, now: now) }
        }
        for local in known
        where local.hub == record.hub && local.inboxID == record.inboxID && open.contains(local.state)
            && !listed.contains(local.requestID)
        {
            if Task.isCancelled { return }
            await settle(local, access: access)
        }
    }

    /// A request this phone has no record of: block it, or open it and store the card.
    private func ingest(_ meta: RequestMeta, access: HubAccess, senders: [SenderRecord], now: UInt64) async {
        let hub = access.record.hub, inboxID = access.record.inboxID
        guard
            let sender = senders.first(where: {
                $0.hub == hub && $0.inboxID == inboxID && $0.senderID == meta.senderID
            })
        else {
            store(blocked(meta, access: access, reason: "unknown_sender", now: now))
            return
        }
        let stored: StoredRequest
        do {
            stored = try await access.client.request(
                inboxID: inboxID, requestID: meta.requestID, deviceToken: access.token)
        } catch {
            return  // not reachable now; the next refresh asks again
        }
        guard stored.meta.senderID == meta.senderID else {
            store(blocked(meta, access: access, reason: "sender_mismatch", now: now))
            return
        }
        guard let handles = try? context.secrets.read(SecretName.hubKeys(hub)),
            let decryptor = try? context.keys.restoreDecryptor(handles: handles)
        else { return }
        do {
            let opened = try openRequest(
                decryptor: decryptor, sender: sender, requestID: stored.meta.requestID, expiresAt: stored.meta.expiresAt,
                enc: stored.enc, ct: stored.ct, now: now)
            guard opened.card.kind == stored.meta.kind else {
                store(blocked(meta, access: access, reason: "kind_mismatch", now: now))
                return
            }
            store(openedRecord(opened, sender: sender, requestID: meta.requestID, now: now))
        } catch {
            store(blocked(meta, access: access, reason: reasonName(error), now: now))
        }
    }

    private func blocked(_ meta: RequestMeta, access: HubAccess, reason: String, now: UInt64) -> CardRecord {
        blockedRecord(
            hub: access.record.hub, inboxID: access.record.inboxID, senderID: meta.senderID,
            requestID: meta.requestID, reason: reason, now: now)
    }

    /// Creates the record unless one exists already (another refresh, an answer or the extension got there first);
    /// an existing record is never replaced.
    private func store(_ record: CardRecord) { _ = try? context.archive.create(record) }

    /// A record that is no longer in the hub's pending list: ask H9 what became of it.
    private func settle(_ local: CardRecord, access: HubAccess) async {
        let stored: StoredRequest
        do {
            stored = try await access.client.request(
                inboxID: local.inboxID, requestID: local.requestID, deviceToken: access.token)
        } catch let error as NetError where error.isGone {
            apply(local, state: .withdrawn)
            return
        } catch {
            return
        }
        switch stored.meta.state {
        case "decided":
            if local.state == .answering, let ours = local.pendingAnswer.flatMap({ try? DecisionWire.parse($0) }),
                stored.decision == ours
            {
                apply(local, state: ours.actionID == "approve" ? .approved : .denied)
            } else {
                // Another device decided first; whatever this phone signed is not what the hub kept.
                apply(local, state: .answeredElsewhere)
            }
        case "cancelled":
            apply(local, state: stored.meta.cancelReason == "answered_elsewhere" ? .answeredElsewhere : .withdrawn)
        case "expired":
            apply(local, state: .expired)
        default:
            break
        }
    }

    private func apply(_ local: CardRecord, state: CardState) {
        _ = try? context.archive.update(
            hub: local.hub, inboxID: local.inboxID, requestID: local.requestID, from: open
        ) {
            $0.state = state
            $0.pendingAnswer = nil
        }
    }

    // MARK: Expiry and the list

    /// A card past its `expires_at` that was never answered is expired, and so is a signed answer that never got
    /// through.
    private func expire(now: UInt64) {
        for record in (try? context.archive.all()) ?? [] where open.contains(record.state) && now > record.expiresAt {
            apply(record, state: .expired)
        }
    }

    private func items(senders: [SenderRecord]) -> [InboxItem] {
        let records = ((try? context.archive.all()) ?? []).sorted {
            ($0.receivedAt, $0.requestID) > ($1.receivedAt, $1.requestID)
        }
        let all = records.map { record -> InboxItem in
            let sender = senders.first {
                $0.hub == record.hub && $0.inboxID == record.inboxID && $0.senderID == record.senderID
            }
            return InboxItem(
                id: record.itemID, record: record,
                card: record.cardBytes.flatMap { try? Card.parse($0) }, senderName: sender?.name ?? "Unknown sender")
        }
        return all.filter { open.contains($0.record.state) } + all.filter { !open.contains($0.record.state) }
    }
}
