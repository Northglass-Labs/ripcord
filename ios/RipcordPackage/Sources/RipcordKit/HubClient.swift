import Foundation
import RipcordCore

/// The inbox and device token the phone got when it first paired with a hub, used to join that inbox.
public typealias InboxJoin = (inboxID: String, deviceToken: String)

/// H3: the hub's answer to a claim.
public struct Claim: Sendable {
    /// The phone's inbox on this hub.
    public let inboxID: String
    /// The new device token; present exactly when the claim opened a new inbox (a `pushCap` was given).
    public let deviceToken: String?
    /// The sender's name, cleaned with `displayName`.
    public let senderName: String
    /// When the pairing slot expires, Unix seconds.
    public let expiresAt: UInt64

    /// Creates a claim result.
    public init(inboxID: String, deviceToken: String?, senderName: String, expiresAt: UInt64) {
        self.inboxID = inboxID
        self.deviceToken = deviceToken
        self.senderName = senderName
        self.expiresAt = expiresAt
    }
}

/// H4: the phone's view of a pairing slot.
public struct DeviceView: Sendable {
    /// `claimed`, `confirmed` or `declined`.
    public let state: String
    /// When the slot expires, Unix seconds.
    public let expiresAt: UInt64
    /// The phone's inbox.
    public let inboxID: String
    /// The sender's name, cleaned with `displayName`.
    public let senderName: String
    /// The sender's ID in the inbox, once confirmed.
    public let senderID: String?
    /// The sender's confirm MAC (32 bytes), once confirmed.
    public let confirmMAC: Data?

    /// Creates a device view.
    public init(
        state: String, expiresAt: UInt64, inboxID: String, senderName: String, senderID: String?, confirmMAC: Data?
    ) {
        self.state = state
        self.expiresAt = expiresAt
        self.inboxID = inboxID
        self.senderName = senderName
        self.senderID = senderID
        self.confirmMAC = confirmMAC
    }
}

/// What the hub says about a request, without its envelope (SPEC section 8.3).
public struct RequestMeta: Sendable {
    /// The request ID (16 bytes, base64url).
    public let requestID: String
    /// The sender that submitted it.
    public let senderID: String
    /// `approval` or `notice`.
    public let kind: CardKind
    /// When the hub stored it, Unix seconds.
    public let createdAt: UInt64
    /// When it expires, Unix seconds.
    public let expiresAt: UInt64
    /// `pending`, `decided`, `cancelled` or `expired`.
    public let state: String
    /// Why it was cancelled, when it was.
    public let cancelReason: String?

    /// Creates request metadata.
    public init(
        requestID: String, senderID: String, kind: CardKind, createdAt: UInt64, expiresAt: UInt64, state: String,
        cancelReason: String?
    ) {
        self.requestID = requestID
        self.senderID = senderID
        self.kind = kind
        self.createdAt = createdAt
        self.expiresAt = expiresAt
        self.state = state
        self.cancelReason = cancelReason
    }
}

/// H9: a request with its envelope.
public struct StoredRequest: Sendable {
    /// The metadata.
    public let meta: RequestMeta
    /// The HPKE encapsulated key (a 65-byte SEC1 point).
    public let enc: Data
    /// The HPKE ciphertext (at least 16 bytes).
    public let ct: Data
    /// The stored decision, once there is one.
    public let decision: DecisionWire?

    /// Creates a stored request.
    public init(meta: RequestMeta, enc: Data, ct: Data, decision: DecisionWire?) {
        self.meta = meta
        self.enc = enc
        self.ct = ct
        self.decision = decision
    }
}

/// The phone's side of the hub API (SPEC section 8.3). The hub is untrusted: every ID, token, key and
/// base64url field it sends is checked before it is returned, and bodies over 64 KiB are refused while
/// they are being read.
public struct HubClient: Sendable {
    private let transport: Transport

    /// Makes a client for one hub. Throws `.badURL` unless `url` is a canonical hub URL (SPEC section 4.2).
    public init(url: String, session: URLSession = .shared) throws {
        transport = try Transport(url: url, session: session)
    }

    /// H3: claims a pairing slot. With `pushCap` the hub opens a new inbox and returns a device token;
    /// with `join` the phone adds this hub's sender to an inbox it already has. Exactly one is given.
    public func claim(
        pairingID: String, keys: DevicePublicKeys, deviceName: String, mac: Data, join: InboxJoin?, pushCap: String?
    ) async throws -> Claim {
        try checkID(pairingID)
        var pairs = [
            ("device_sig_pub", Base64URL.encode(keys.sig.sec1)),
            ("device_sig_strict_pub", Base64URL.encode(keys.sigStrict.sec1)),
            ("device_kem_pub", Base64URL.encode(keys.kem.sec1)),
            ("device_name", deviceName),
            ("mac", Base64URL.encode(mac)),
        ]
        var bearer: String?
        switch (join, pushCap) {
        case (nil, let cap?):
            guard isToken(cap) else { throw NetError.badResponse("push_cap") }
            pairs.append(("push_cap", cap))
        case (let join?, nil):
            try checkID(join.inboxID)
            pairs.append(("inbox_id", join.inboxID))
            bearer = join.deviceToken
        default:
            throw NetError.badResponse("claim")
        }
        let data = try await transport.send(
            "POST", "/v1/pairings/\(pairingID)/claim", token: bearer, body: jsonObjectBody(pairs), success: 200)
        let object = try parseObject(data)
        let inboxID = try idField(object, "inbox_id")
        let deviceToken: String?
        if pushCap != nil {
            deviceToken = try tokenField(object, "device_token")
        } else {
            guard object["device_token"] == nil else { throw NetError.badResponse("device_token") }
            deviceToken = nil
        }
        return Claim(
            inboxID: inboxID, deviceToken: deviceToken,
            senderName: displayName(try stringField(object, "sender_name")),
            expiresAt: try numberField(object, "expires_at"))
    }

    /// H4: the phone's view of its pairing slot, waiting up to `wait` seconds (0 to 25) for a change.
    public func deviceView(pairingID: String, deviceToken: String, wait: Int) async throws -> DeviceView {
        try checkID(pairingID)
        guard (0...25).contains(wait) else { throw NetError.badResponse("wait") }
        let data = try await transport.send(
            "GET", "/v1/pairings/\(pairingID)?wait=\(wait)", token: deviceToken, timeout: 40, success: 200)
        let object = try parseObject(data)
        let state = try stringField(object, "state")
        guard ["claimed", "confirmed", "declined"].contains(state) else { throw NetError.badResponse("state") }
        var senderID: String?
        if let value = object["sender_id"], !(value is NSNull) { senderID = try idField(object, "sender_id") }
        var confirmMAC: Data?
        if let value = object["confirm_mac"], !(value is NSNull) {
            guard let text = value as? String, let bytes = try? Base64URL.decode(text), bytes.count == 32 else {
                throw NetError.badResponse("confirm_mac")
            }
            confirmMAC = bytes
        }
        if state == "confirmed" {
            guard senderID != nil else { throw NetError.badResponse("sender_id") }
            guard confirmMAC != nil else { throw NetError.badResponse("confirm_mac") }
        }
        return DeviceView(
            state: state, expiresAt: try numberField(object, "expires_at"), inboxID: try idField(object, "inbox_id"),
            senderName: displayName(try stringField(object, "sender_name")), senderID: senderID,
            confirmMAC: confirmMAC)
    }

    /// H6: declines a pairing slot.
    public func decline(pairingID: String, deviceToken: String) async throws {
        try checkID(pairingID)
        _ = try await transport.send("POST", "/v1/pairings/\(pairingID)/decline", token: deviceToken, success: 204)
    }

    /// H8: the inbox's pending requests, oldest first, without envelopes.
    public func pending(inboxID: String, deviceToken: String) async throws -> [RequestMeta] {
        try checkID(inboxID)
        let data = try await transport.send("GET", "/v1/inboxes/\(inboxID)/requests", token: deviceToken, success: 200)
        guard let list = try parseObject(data)["requests"] as? [Any] else { throw NetError.badResponse("requests") }
        return try list.map {
            guard let object = $0 as? [String: Any] else { throw NetError.badResponse("requests") }
            return try Self.meta(object)
        }
    }

    /// H9: one request with its envelope. `timeout` is 15 seconds unless the caller (the notification
    /// extension) has less time.
    public func request(
        inboxID: String, requestID: String, deviceToken: String, timeout: TimeInterval = 15
    ) async throws -> StoredRequest {
        try checkID(inboxID)
        try checkID(requestID)
        let data = try await transport.send(
            "GET", "/v1/inboxes/\(inboxID)/requests/\(requestID)", token: deviceToken, timeout: timeout, success: 200)
        let object = try parseObject(data)
        let meta = try Self.meta(object)
        guard meta.requestID == requestID else { throw NetError.badResponse("request_id") }
        guard let enc = try? Base64URL.decode(try stringField(object, "enc")),
            let key = try? KemPublicKey(sec1: enc)
        else { throw NetError.badResponse("enc") }
        guard let ct = try? Base64URL.decode(try stringField(object, "ct")), ct.count >= 16 else {
            throw NetError.badResponse("ct")
        }
        var decision: DecisionWire?
        if let value = object["decision"], !(value is NSNull) {
            guard let dictionary = value as? [String: Any],
                let bytes = try? JSONSerialization.data(withJSONObject: dictionary),
                let parsed = try? DecisionWire.parse(bytes)
            else { throw NetError.badResponse("decision") }
            decision = parsed
        }
        return StoredRequest(meta: meta, enc: key.sec1, ct: ct, decision: decision)
    }

    /// H10: posts a signed decision. The identical decision again is not an error (the hub answers 200).
    public func decide(inboxID: String, requestID: String, deviceToken: String, wire: DecisionWire) async throws {
        try checkID(inboxID)
        try checkID(requestID)
        let data = try await transport.send(
            "POST", "/v1/inboxes/\(inboxID)/requests/\(requestID)/decision", token: deviceToken, body: wire.json(),
            success: 200)
        guard try stringField(try parseObject(data), "state") == "decided" else { throw NetError.badResponse("state") }
    }

    /// H14: the senders paired with this inbox; names are cleaned with `displayName`.
    public func senders(inboxID: String, deviceToken: String) async throws -> [(senderID: String, name: String)] {
        try checkID(inboxID)
        let data = try await transport.send("GET", "/v1/inboxes/\(inboxID)/senders", token: deviceToken, success: 200)
        guard let list = try parseObject(data)["senders"] as? [Any] else { throw NetError.badResponse("senders") }
        return try list.map {
            guard let object = $0 as? [String: Any] else { throw NetError.badResponse("senders") }
            return (try idField(object, "sender_id"), displayName(try stringField(object, "name")))
        }
    }

    /// H15: removes a sender from the inbox.
    public func removeSender(inboxID: String, senderID: String, deviceToken: String) async throws {
        try checkID(inboxID)
        try checkID(senderID)
        _ = try await transport.send(
            "DELETE", "/v1/inboxes/\(inboxID)/senders/\(senderID)", token: deviceToken, success: 204)
    }

    /// H16: deletes the inbox and everything in it.
    public func deleteInbox(inboxID: String, deviceToken: String) async throws {
        try checkID(inboxID)
        _ = try await transport.send("DELETE", "/v1/inboxes/\(inboxID)", token: deviceToken, success: 204)
    }

    /// H13: gives the inbox a new push capability.
    public func setPushCap(inboxID: String, deviceToken: String, pushCap: String) async throws {
        try checkID(inboxID)
        guard isToken(pushCap) else { throw NetError.badResponse("push_cap") }
        _ = try await transport.send(
            "PUT", "/v1/inboxes/\(inboxID)/device", token: deviceToken,
            body: jsonObjectBody([("push_cap", pushCap)]), success: 204)
    }

    private static func meta(_ object: [String: Any]) throws -> RequestMeta {
        let requestID = try stringField(object, "request_id")
        guard let id = try? Base64URL.decode(requestID), id.count == 16 else { throw NetError.badResponse("request_id") }
        guard let kind = CardKind(rawValue: try stringField(object, "kind")) else { throw NetError.badResponse("kind") }
        let state = try stringField(object, "state")
        guard ["pending", "decided", "cancelled", "expired"].contains(state) else { throw NetError.badResponse("state") }
        var reason: String?
        if let value = object["cancel_reason"], !(value is NSNull) { reason = try stringField(object, "cancel_reason") }
        return RequestMeta(
            requestID: requestID, senderID: try idField(object, "sender_id"), kind: kind,
            createdAt: try numberField(object, "created_at"), expiresAt: try numberField(object, "expires_at"),
            state: state, cancelReason: reason)
    }
}
