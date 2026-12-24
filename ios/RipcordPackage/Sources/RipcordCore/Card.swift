import Foundation

/// What a card asks of the person (SPEC section 5.1).
public enum CardKind: String, Sendable {
    /// Needs an answer.
    case approval
    /// Informational only.
    case notice
}

/// How urgent a card is.
public enum Severity: String, Sendable {
    /// Informational.
    case info
    /// Needs attention.
    case warning
    /// Needs attention now; an approval at this level needs `biometric`.
    case critical
}

/// The user verification an answer needs.
public enum CardAuth: String, Sendable {
    /// No answer is needed (notices).
    case none
    /// The phone is unlocked; answered with `dk_sig`.
    case unlock
    /// Face ID for each use; answered with `dk_sig_strict`.
    case biometric
}

/// A key-value detail on a card.
public struct CardField: Equatable, Sendable {
    /// Label.
    public let k: String
    /// Value.
    public let v: String

    /// Creates a field.
    public init(k: String, v: String) {
        self.k = k
        self.v = v
    }
}

/// An action a person can pick on a card.
public struct CardAction: Equatable, Sendable {
    /// Action ID: `approve` or `deny` in version 1.
    public let id: String
    /// Button label.
    public let label: String
    /// `default` or `destructive`.
    public let style: String

    /// Creates an action.
    public init(id: String, label: String, style: String) {
        self.id = id
        self.label = label
        self.style = style
    }
}

/// A parsed, validated card (SPEC section 5). Parsing never re-serializes: keep the received bytes.
public struct Card: Equatable, Sendable {
    /// Approval or notice.
    public let kind: CardKind
    /// The request ID, strict base64url of 16 bytes.
    public let requestID: String
    /// Title; not blank.
    public let title: String
    /// Optional body text.
    public let body: String?
    /// Key-value details; empty when absent.
    public let fields: [CardField]
    /// Severity.
    public let severity: Severity
    /// Actions; `approve` then `deny` for approvals, empty for notices.
    public let actions: [CardAction]
    /// What the phone must check before signing an answer.
    public let auth: CardAuth
    /// The sender's description (`source.sender`), if given.
    public let source: String?
    /// Creation time, Unix seconds.
    public let createdAt: UInt64
    /// Expiry time, Unix seconds.
    public let expiresAt: UInt64

    /// Creates a card from already-validated parts. Use `parse(_:)` for received bytes.
    public init(
        kind: CardKind, requestID: String, title: String, body: String?, fields: [CardField],
        severity: Severity, actions: [CardAction], auth: CardAuth, source: String?,
        createdAt: UInt64, expiresAt: UInt64
    ) {
        self.kind = kind
        self.requestID = requestID
        self.title = title
        self.body = body
        self.fields = fields
        self.severity = severity
        self.actions = actions
        self.auth = auth
        self.source = source
        self.createdAt = createdAt
        self.expiresAt = expiresAt
    }

    /// Parses and validates card bytes in the order of SPEC section 5.2. Unknown fields are
    /// ignored; duplicate keys are not detected (a SHOULD in SPEC section 5.1, recorded in ADR-006).
    /// Throws `.invalidCard(reason)` or `.unsupportedVersion`.
    public static func parse(_ bytes: Data) throws -> Card {
        let json = RipcordError.invalidCard("json")
        guard bytes.count <= 2048 else { throw RipcordError.invalidCard("size") }
        guard String(data: bytes, encoding: .utf8) != nil,
            let object = try? JSONSerialization.jsonObject(with: bytes),
            let root = object as? [String: Any]
        else { throw json }

        // `v` alone first.
        guard let version = root["v"], let v = exactUInt64(version) else { throw json }
        guard v == 1 else { throw RipcordError.unsupportedVersion }

        // The full decode with exact types.
        func string(_ key: String, in dict: [String: Any]) throws -> String {
            guard let s = dict[key] as? String, !isNumber(dict[key]) else { throw json }
            return s
        }
        func optionalString(_ key: String, in dict: [String: Any]) throws -> String? {
            guard let value = dict[key], !(value is NSNull) else { return nil }
            guard let s = value as? String, !isNumber(value) else { throw json }
            return s
        }
        func integer(_ key: String) throws -> UInt64 {
            guard let value = root[key], let n = exactUInt64(value) else { throw json }
            return n
        }
        func objects(_ key: String, required: Bool) throws -> [[String: Any]] {
            guard let value = root[key], !(value is NSNull) else {
                if required { throw json }
                return []
            }
            guard let list = value as? [Any] else { throw json }
            return try list.map {
                guard let d = $0 as? [String: Any] else { throw json }
                return d
            }
        }

        guard let kind = CardKind(rawValue: try string("kind", in: root)) else { throw json }
        let requestID = try string("request_id", in: root)
        let title = try string("title", in: root)
        let body = try optionalString("body", in: root)
        let fields = try objects("fields", required: false).map {
            CardField(k: try string("k", in: $0), v: try string("v", in: $0))
        }
        guard let severity = Severity(rawValue: try string("severity", in: root)) else { throw json }
        let actions = try objects("actions", required: true).map { dict -> CardAction in
            let style = try string("style", in: dict)
            guard style == "default" || style == "destructive" else { throw json }
            return CardAction(id: try string("id", in: dict), label: try string("label", in: dict), style: style)
        }
        guard let auth = CardAuth(rawValue: try string("auth", in: root)) else { throw json }
        var source: String?
        if let value = root["source"], !(value is NSNull) {
            guard let dict = value as? [String: Any] else { throw json }
            source = try string("sender", in: dict)
        }
        let createdAt = try integer("created_at")
        let expiresAt = try integer("expires_at")

        // SPEC section 5.2 rules, in order.
        guard let id = try? Base64URL.decode(requestID), id.count == 16 else {
            throw RipcordError.invalidCard("request_id")
        }
        func blank(_ s: String) -> Bool { s.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
        guard !blank(title) else { throw RipcordError.invalidCard("title") }
        switch kind {
        case .approval:
            guard actions.map(\.id) == ["approve", "deny"], !actions.contains(where: { blank($0.label) }) else {
                throw RipcordError.invalidCard("approval_actions")
            }
            guard auth != .none else { throw RipcordError.invalidCard("approval_auth") }
            guard severity != .critical || auth == .biometric else { throw RipcordError.invalidCard("critical_auth") }
        case .notice:
            guard actions.isEmpty else { throw RipcordError.invalidCard("notice_actions") }
            guard auth == .none else { throw RipcordError.invalidCard("notice_auth") }
        }
        guard expiresAt > createdAt else { throw RipcordError.invalidCard("expiry") }

        return Card(
            kind: kind, requestID: requestID, title: title, body: body, fields: fields,
            severity: severity, actions: actions, auth: auth, source: source,
            createdAt: createdAt, expiresAt: expiresAt)
    }
}

/// True for an `NSNumber` that is really a JSON number or boolean (not a string).
private func isNumber(_ value: Any?) -> Bool { value is NSNumber }

/// A JSON integer that fits `UInt64` (shared with `DecisionWire.parse` and, at `package` access, with
/// RipcordKit); booleans, fractions, negatives and strings give nil.
package func exactUInt64(_ value: Any) -> UInt64? {
    guard let number = value as? NSNumber, CFGetTypeID(number) == CFNumberGetTypeID() else { return nil }
    // Foundation reports values above Int64.max as unsigned ("Q"); fractions and exponents as doubles.
    switch String(cString: number.objCType) {
    case "Q", "L":
        return number.uint64Value
    case "q", "l", "i", "s":
        let n = number.int64Value
        return n >= 0 ? UInt64(n) : nil
    default:
        return nil
    }
}

/// Everything the phone knows about a card before opening it (the push or the fetched metadata).
public struct CardContext: Sendable {
    /// The inbox the card was delivered to.
    public let inboxID: String
    /// The sender the metadata names.
    public let senderID: String
    /// The request ID the metadata names.
    public let requestID: String
    /// The expiry the metadata names, Unix seconds.
    public let expiresAt: UInt64

    /// Bundles the routing metadata.
    public init(inboxID: String, senderID: String, requestID: String, expiresAt: UInt64) {
        self.inboxID = inboxID
        self.senderID = senderID
        self.requestID = requestID
        self.expiresAt = expiresAt
    }
}

/// A card that passed every check of SPEC section 6.2.
public struct OpenedCard: Sendable {
    /// The parsed card.
    public let card: Card
    /// The exact received card bytes (never re-serialized).
    public let bytes: Data
    /// SHA-256 of `bytes`.
    public let hash: Data

    /// Wraps card bytes that the phone already opened and stored itself (RipcordKit re-reads them from its archive
    /// to sign an answer). Never call it with bytes that were not opened by `openCard`.
    package init(card: Card, bytes: Data, hash: Data) {
        self.card = card
        self.bytes = bytes
        self.hash = hash
    }
}
