import Foundation
import RipcordCore

/// How an answer ended.
public enum AnswerOutcome: Equatable, Sendable {
    /// The hub has this phone's decision.
    case sent
    /// The hub already holds a different decision.
    case alreadyDecided
    /// The sender cancelled the request.
    case cancelled
    /// The card expired first.
    case expired
    /// The card expired while the signed answer was still unsent: the stored answer was discarded, and nothing
    /// will be sent for this request.
    case expiredUnsent
    /// It did not get through; the text is a short code. A signed answer that has not expired is kept and posted
    /// again by `resumePending`.
    case failed(String)
}

private let open: Set<CardState> = [.pending, .answering]

/// Lets one call at a time run the signing step for a request, across every `Answering` value in the process.
private actor SigningGate {
    static let shared = SigningGate()
    private var held: Set<String> = []
    private var waiting: [String: [CheckedContinuation<Void, Never>]] = [:]

    func acquire(_ key: String) async {
        if held.insert(key).inserted { return }
        await withCheckedContinuation { waiting[key, default: []].append($0) }
    }

    func release(_ key: String) {
        if var queue = waiting[key], !queue.isEmpty {
            queue.removeFirst().resume()
            waiting[key] = queue.isEmpty ? nil : queue
        } else {
            held.remove(key)
        }
    }
}

/// Signs answers and gets them to the hub (SPEC section 7).
public struct Answering: Sendable {
    private let context: PhoneContext
    private let timing: Timing

    /// Answering over `context`; `timing` is the clock and the sleep (tests inject their own).
    public init(context: PhoneContext, timing: Timing = .system) {
        self.context = context
        self.timing = timing
    }

    // MARK: Answer

    /// Signs `action` (`approve` or `deny`) for the card behind `item`, stores the signed decision in the record
    /// before the first post, then posts it (H10), retrying after 1, 2, 4, 8 and then every 15 seconds until the
    /// card expires. A `biometric` card is signed with the strict key for both actions, an `unlock` card with the
    /// standard key. Only the record in the archive counts: its bytes are the card this phone opened.
    public func answer(_ item: InboxItem, action: String, now: UInt64) async -> AnswerOutcome {
        let id = item.record
        // One request is signed by one call at a time, so a request never gets two signatures.
        let key = "\(id.hub)\n\(id.inboxID)\n\(id.requestID)"
        await SigningGate.shared.acquire(key)
        let step = prepare(id, action: action, now: now)
        await SigningGate.shared.release(key)
        switch step {
        case .finished(let outcome): return outcome
        case .post(let record, let wire): return await post(record, wire: wire)
        }
    }

    private enum Step {
        case finished(AnswerOutcome)
        case post(CardRecord, DecisionWire)
    }

    /// The part of an answer that must not run twice at once: decide from the stored record, sign, and store the
    /// signed decision. A stored decision is reused, never replaced.
    private func prepare(_ id: CardRecord, action: String, now: UInt64) -> Step {
        for _ in 0..<3 {
            guard
                let record = try? context.archive.record(hub: id.hub, inboxID: id.inboxID, requestID: id.requestID)
            else { return .finished(.failed("unknown_request")) }
            switch record.state {
            case .pending:
                break
            case .answering:
                // A second tap, or a relaunch: the stored decision goes out again, never a second signature. A
                // tap on the other button cannot change it.
                guard let stored = record.pendingAnswer, let wire = try? DecisionWire.parse(stored) else {
                    return .finished(.failed("pending_answer"))
                }
                return wire.actionID == action ? .post(record, wire) : .finished(.failed("answer_pending"))
            case .approved: return .finished(action == "approve" ? .sent : .alreadyDecided)
            case .denied: return .finished(action == "deny" ? .sent : .alreadyDecided)
            case .answeredElsewhere: return .finished(.alreadyDecided)
            case .withdrawn: return .finished(.cancelled)
            case .expired: return .finished(.expired)
            case .notice, .blocked: return .finished(.failed("not_answerable"))
            }
            guard let bytes = record.cardBytes, let card = try? Card.parse(bytes), card.kind == .approval,
                card.actions.contains(where: { $0.id == action })
            else { return .finished(.failed("not_answerable")) }
            guard now <= card.expiresAt else {
                finish(record, state: .expired)
                return .finished(.expired)
            }
            guard let handles = try? context.secrets.read(SecretName.hubKeys(record.hub)),
                let keys = try? context.keys.restore(handles: handles)
            else { return .finished(.failed("keys")) }
            // The key follows the card's `auth`; `signDecision` does not choose it.
            let strict = card.auth == .biometric
            let wire: DecisionWire
            do {
                wire = try signDecision(
                    strict ? keys.sigStrict : keys.sig, kind: strict ? .strict : .std, inboxID: record.inboxID,
                    senderID: record.senderID, card: OpenedCard(card: card, bytes: bytes, hash: sha256(bytes)),
                    actionID: action, decidedAt: now)
            } catch {
                return .finished(.failed("signing"))
            }
            do {
                let stored = try context.archive.update(
                    hub: record.hub, inboxID: record.inboxID, requestID: record.requestID, from: [.pending]
                ) {
                    $0.state = .answering
                    $0.pendingAnswer = wire.json()
                }
                if let stored { return .post(stored, wire) }
                // Another process moved the record first: read it again and continue from what it holds.
            } catch {
                return .finished(.failed("storage"))
            }
        }
        return .finished(.failed("storage"))
    }

    /// Posts every stored decision whose card has not expired; one past its expiry is marked expired. The posts
    /// run side by side and stop when the task is cancelled.
    public func resumePending(now: UInt64) async {
        let waiting = ((try? context.archive.all()) ?? []).filter { $0.state == .answering }
        await withTaskGroup(of: Void.self) { group in
            for record in waiting {
                if now > record.expiresAt {
                    finish(record, state: .expired)
                } else if let stored = record.pendingAnswer, let wire = try? DecisionWire.parse(stored) {
                    group.addTask { _ = await post(record, wire: wire) }
                }
            }
        }
    }

    // MARK: Posting

    private func finish(_ record: CardRecord, state: CardState) {
        _ = try? context.archive.update(
            hub: record.hub, inboxID: record.inboxID, requestID: record.requestID, from: open
        ) {
            $0.state = state
            $0.pendingAnswer = nil
        }
    }

    private func delay(after attempt: Int) -> Double {
        let steps: [Double] = [1, 2, 4, 8]
        return attempt < steps.count ? steps[attempt] : 15
    }

    /// Posts `wire`, the identical bytes every time, until the hub takes it or says why it cannot. A cancelled task
    /// stops at once and leaves the record as it is, so the answer is posted again later.
    private func post(_ record: CardRecord, wire: DecisionWire) async -> AnswerOutcome {
        guard let access = try? context.access(hub: record.hub, inboxID: record.inboxID) else {
            return .failed("not_paired")
        }
        var attempt = 0
        while true {
            if Task.isCancelled { return .failed("cancelled") }
            if timing.now() > record.expiresAt {
                finish(record, state: .expired)
                return .expiredUnsent
            }
            var wait = delay(after: attempt)
            do {
                try await access.client.decide(
                    inboxID: record.inboxID, requestID: record.requestID, deviceToken: access.token, wire: wire)
                finish(record, state: wire.actionID == "approve" ? .approved : .denied)
                return .sent
            } catch is CancellationError {
                return .failed("cancelled")
            } catch let error as NetError {
                // `HubClient` can report a cancelled body as a network error: never retry after a cancel.
                if Task.isCancelled { return .failed("cancelled") }
                switch error {
                case .status(409, "already_decided", _):
                    finish(record, state: .answeredElsewhere)
                    return .alreadyDecided
                case .status(409, "cancelled", _):
                    finish(record, state: await cancelState(record, access))
                    return .cancelled
                case .status(409, "expired", _):
                    finish(record, state: .expired)
                    return .expired
                case .status(404, _, _):
                    finish(record, state: .withdrawn)
                    return .cancelled
                case .unreachable:
                    break
                case .status(let status, _, let retryAfter) where status >= 500 || status == 429 || status == 408:
                    if let retryAfter { wait = max(wait, Double(min(retryAfter, 60))) }
                case .status(_, let code, _):
                    return .failed(code)
                case .badURL, .badResponse:
                    return .failed("bad_response")
                }
            } catch {
                return .failed("error")
            }
            do { try await timing.sleep(wait) } catch { return .failed("cancelled") }
            attempt += 1
        }
    }

    /// Why the sender cancelled: asks H9 once; anything unclear reads as withdrawn.
    private func cancelState(_ record: CardRecord, _ access: HubAccess) async -> CardState {
        let stored = try? await access.client.request(
            inboxID: record.inboxID, requestID: record.requestID, deviceToken: access.token)
        return stored?.meta.cancelReason == "answered_elsewhere" ? .answeredElsewhere : .withdrawn
    }

    // MARK: Senders and hubs

    /// H15 with the device token, then forgets the sender here. A sender the hub no longer knows is forgotten too;
    /// a network failure throws and changes nothing. Its unanswered cards are withdrawn.
    public func removeSender(_ sender: SenderRecord) async throws {
        if let access = try context.access(hub: sender.hub, inboxID: sender.inboxID) {
            do {
                try await access.client.removeSender(
                    inboxID: sender.inboxID, senderID: sender.senderID, deviceToken: access.token)
            } catch let error as NetError where error.isGone {}
        }
        var state = try context.state.load()
        state.senders.removeAll {
            $0.hub == sender.hub && $0.inboxID == sender.inboxID && $0.senderID == sender.senderID
        }
        try context.state.save(state)
        for record in try context.archive.all()
        where record.hub == sender.hub && record.inboxID == sender.inboxID && record.senderID == sender.senderID {
            finish(record, state: .withdrawn)
        }
    }

    /// H16 (deletes the inbox), then the relay, then forgets the hub's keys, token, senders and records. A hub or
    /// relay that already forgot this phone is fine; a failure of H16 throws and keeps everything, so the call can
    /// be repeated. While another hub remains, R6 revokes this hub's capability and a failure throws. When this is
    /// the last hub, R4 alone removes the phone from the relay (and its capabilities with it): a 401 or 404 counts
    /// as done and the relay secret and marker are deleted, and any other failure keeps them for later and throws
    /// nothing, because the person has left either way.
    public func leaveHub(_ hub: HubRecord) async throws {
        let isLast = try context.state.load().hubs.allSatisfy { $0.hub == hub.hub && $0.inboxID == hub.inboxID }
        if let access = try context.access(hub: hub.hub, inboxID: hub.inboxID) {
            do {
                try await access.client.deleteInbox(inboxID: hub.inboxID, deviceToken: access.token)
            } catch let error as NetError where error.isGone {}
        }
        let relaySecret = try context.secrets.read(SecretName.relaySecret).map { String(decoding: $0, as: UTF8.self) }
        if let relaySecret, !isLast {
            do {
                try await context.relay.revokeCap(secret: relaySecret, capID: hub.capID)
            } catch let error as NetError where error.isGone {}
        }
        try context.secrets.delete(SecretName.hubToken(hub.hub))
        try context.secrets.delete(SecretName.hubKeys(hub.hub))
        var state = try context.state.load()
        state.hubs.removeAll { $0.hub == hub.hub && $0.inboxID == hub.inboxID }
        state.senders.removeAll { $0.hub == hub.hub && $0.inboxID == hub.inboxID }
        try context.state.save(state)
        try context.archive.remove(hub: hub.hub, inboxID: hub.inboxID)
        if isLast, let relaySecret { await removeRelayRegistration(secret: relaySecret) }
    }

    /// R4, best effort: forgets the relay secret and marker once the relay no longer knows this phone.
    private func removeRelayRegistration(secret: String) async {
        do {
            try await context.relay.remove(secret: secret)
        } catch let error as NetError where error.isGone {
        } catch {
            return
        }
        try? context.secrets.delete(SecretName.relaySecret)
        try? context.secrets.delete(SecretName.relayApns)
    }
}
