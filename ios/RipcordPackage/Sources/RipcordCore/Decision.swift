import Foundation

/// Which phone signing key answered a card (SPEC section 7.2).
public enum KeyKind: String, Sendable {
    /// `dk_sig`.
    case std
    /// `dk_sig_strict`, which needs Face ID for each use.
    case strict
}

/// A decision as posted to the hub (SPEC section 7.3).
public struct DecisionWire: Equatable, Sendable {
    /// The chosen action, `approve` or `deny`.
    public let actionID: String
    /// The phone's clock when it decided, Unix seconds.
    public let decidedAt: UInt64
    /// Which key signed.
    public let key: KeyKind
    /// Base64url of the 64-byte signature over the decision message.
    public let sigD: String

    /// Creates a decision from its four fields.
    public init(actionID: String, decidedAt: UInt64, key: KeyKind, sigD: String) {
        self.actionID = actionID
        self.decidedAt = decidedAt
        self.key = key
        self.sigD = sigD
    }

    /// The wire JSON: `{"action_id":…,"decided_at":…,"key":…,"sig_d":…}` in this order, no spaces.
    public func json() -> Data {
        func quoted(_ text: String) -> String {
            let encoder = JSONEncoder()
            encoder.outputFormatting = .withoutEscapingSlashes
            // Encoding a String cannot fail.
            return String(decoding: (try? encoder.encode(text)) ?? Data("\"\"".utf8), as: UTF8.self)
        }
        let text = "{\"action_id\":\(quoted(actionID)),\"decided_at\":\(decidedAt),"
            + "\"key\":\(quoted(key.rawValue)),\"sig_d\":\(quoted(sigD))}"
        return Data(text.utf8)
    }

    /// Parses a decision strictly: an object with the four fields, each of its exact type (unknown fields are ignored, SPEC
    /// section 8), `decided_at` an
    /// exact non-negative integer (not a boolean, fraction or string), `key` `std` or `strict`,
    /// the others strings. `sig_d` is not decoded here; `verifyDecision` does that.
    /// Throws `.malformed("decision")`.
    public static func parse(_ data: Data) throws -> DecisionWire {
        let bad = RipcordError.malformed("decision")
        guard String(data: data, encoding: .utf8) != nil,
            let object = try? JSONSerialization.jsonObject(with: data),
            let root = object as? [String: Any],
            let action = root["action_id"] as? String,
            let decidedValue = root["decided_at"], let decided = exactUInt64(decidedValue),
            let keyText = root["key"] as? String, let key = KeyKind(rawValue: keyText),
            let sigD = root["sig_d"] as? String
        else { throw bad }
        return DecisionWire(actionID: action, decidedAt: decided, key: key, sigD: sigD)
    }
}

/// `D = msg("ripcord-decision-v1", inbox_id, sender_id, request_id, sha256(card_bytes), action_id,
/// decided_at, expires_at)` (SPEC section 7.1).
public func decisionMessage(
    inboxID: String, senderID: String, card: OpenedCard, actionID: String, decidedAt: UInt64
) -> Data {
    msg([
        .string(DomainTag.decision), .string(inboxID), .string(senderID),
        .string(card.card.requestID), .bytes(card.hash), .string(actionID),
        .u64(decidedAt), .u64(card.card.expiresAt),
    ])
}

/// Signs a decision with the signer the caller chose for `kind`. The caller picks the key
/// (`strict` for every `biometric` card); this does not check the action against the card.
public func signDecision(
    _ signer: MessageSigner, kind: KeyKind, inboxID: String, senderID: String, card: OpenedCard,
    actionID: String, decidedAt: UInt64
) throws -> DecisionWire {
    let message = decisionMessage(
        inboxID: inboxID, senderID: senderID, card: card, actionID: actionID, decidedAt: decidedAt)
    let signature = try signer.sign(message)
    return DecisionWire(
        actionID: actionID, decidedAt: decidedAt, key: kind, sigD: Base64URL.encode(signature.raw))
}

/// Verifies a decision in the order of SPEC section 7.4 and stops at the first failure:
/// unknown action (also any action on a notice), wrong key for the card's `auth`, decided after
/// expiry, malformed `sig_d`, bad signature. Returns true exactly when the action is `approve`.
public func verifyDecision(
    device: DevicePublicKeys, inboxID: String, senderID: String, card: OpenedCard, wire: DecisionWire
) throws -> Bool {
    let parsed = card.card
    guard parsed.kind == .approval, parsed.actions.contains(where: { $0.id == wire.actionID }) else {
        throw RipcordError.unknownAction
    }
    if parsed.auth == .biometric && wire.key != .strict { throw RipcordError.wrongKeyForAuth }
    if wire.decidedAt > parsed.expiresAt { throw RipcordError.decidedAfterExpiry }
    let signature: Signature
    do {
        signature = try Signature(raw: try Base64URL.decode(wire.sigD))
    } catch {
        throw RipcordError.malformed("sig_d")
    }
    let message = decisionMessage(
        inboxID: inboxID, senderID: senderID, card: card, actionID: wire.actionID,
        decidedAt: wire.decidedAt)
    let key = wire.key == .std ? device.sig : device.sigStrict
    guard key.isValid(signature, for: message) else { throw RipcordError.badSignature }
    return wire.actionID == "approve"
}
