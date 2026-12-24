import CryptoKit
import Foundation
import RipcordCore
import Testing

@testable import RipcordKit

private let hub = "https://hub.example.com"
private let relay = "https://relay.example.com"
private func token(_ byte: UInt8) -> String { Base64URL.encode(Data(repeating: byte, count: 32)) }
private let deviceToken = token(1)
private let otherToken = token(2)
private let pairingID = Base64URL.encode(Data(repeating: 3, count: 16))
private let inboxID = Base64URL.encode(Data(repeating: 4, count: 16))
private let senderID = Base64URL.encode(Data(repeating: 5, count: 16))
private let requestID = Base64URL.encode(Data(repeating: 6, count: 16))
private let mac = Data(repeating: 9, count: 32)
private let macText = Base64URL.encode(mac)

private func publicKeys() throws -> DevicePublicKeys {
    func sig() throws -> SigningPublicKey {
        try SigningPublicKey(sec1: P256.Signing.PrivateKey().publicKey.x963Representation)
    }
    return DevicePublicKeys(
        sig: try sig(), sigStrict: try sig(),
        kem: try KemPublicKey(sec1: P256.KeyAgreement.PrivateKey().publicKey.x963Representation))
}

private func hubClient() throws -> HubClient { try HubClient(url: hub, session: StubProtocol.session()) }
private func relayClient() throws -> RelayClient { try RelayClient(url: relay, session: StubProtocol.session()) }

private func claimJSON(inbox: String = inboxID, device: String? = deviceToken, name: String = "studio mac", expires: String = "1795581772") -> String {
    let tokenPart = device.map { "\"device_token\":\"\($0)\"," } ?? ""
    return "{\"inbox_id\":\"\(inbox)\",\(tokenPart)\"sender_name\":\"\(name)\",\"expires_at\":\(expires)}"
}

extension StubbedNetwork {
@Suite struct ClientTests {
    @Test func claims_send_keys_and_mac() async throws {
        let keys = try publicKeys()
        let client = try hubClient()

        StubProtocol.script([.json(200, claimJSON())])
        let claim = try await client.claim(
            pairingID: pairingID, keys: keys, deviceName: "Test iPhone", mac: mac, join: nil, pushCap: otherToken)
        #expect(claim.inboxID == inboxID)
        #expect(claim.deviceToken == deviceToken)
        #expect(claim.senderName == "studio mac")
        #expect(claim.expiresAt == 1_795_581_772)
        let sent = try #require(StubProtocol.recorded.first)
        #expect(sent.method == "POST")
        #expect(sent.url == "\(hub)/v1/pairings/\(pairingID)/claim")
        #expect(sent.header("Authorization") == nil)
        #expect(sent.header("Content-Type") == "application/json")
        #expect(sent.timeout == 15)
        let expected =
            "{\"device_sig_pub\":\"\(Base64URL.encode(keys.sig.sec1))\","
            + "\"device_sig_strict_pub\":\"\(Base64URL.encode(keys.sigStrict.sec1))\","
            + "\"device_kem_pub\":\"\(Base64URL.encode(keys.kem.sec1))\","
            + "\"device_name\":\"Test iPhone\",\"mac\":\"\(macText)\",\"push_cap\":\"\(otherToken)\"}"
        #expect(sent.bodyText == expected)

        StubProtocol.script([.json(200, claimJSON(device: nil))])
        let joined = try await client.claim(
            pairingID: pairingID, keys: keys, deviceName: "Test iPhone", mac: mac,
            join: (inboxID: inboxID, deviceToken: deviceToken), pushCap: nil)
        #expect(joined.deviceToken == nil)
        let join = try #require(StubProtocol.recorded.first)
        #expect(join.header("Authorization") == "Bearer \(deviceToken)")
        #expect(join.bodyText.hasSuffix("\"mac\":\"\(macText)\",\"inbox_id\":\"\(inboxID)\"}"))
        #expect(!join.bodyText.contains("push_cap"))

        StubProtocol.script([.json(200, claimJSON(device: nil))])
        await #expect(throws: NetError.badResponse("device_token")) {
            _ = try await client.claim(
                pairingID: pairingID, keys: keys, deviceName: "Test iPhone", mac: mac, join: nil, pushCap: otherToken)
        }
        // A join answer must not carry a token either.
        StubProtocol.script([.json(200, claimJSON())])
        await #expect(throws: NetError.badResponse("device_token")) {
            _ = try await client.claim(
                pairingID: pairingID, keys: keys, deviceName: "Test iPhone", mac: mac,
                join: (inboxID: inboxID, deviceToken: deviceToken), pushCap: nil)
        }
    }

    @Test func responses_are_validated() async throws {
        let client = try hubClient()
        let keys = try publicKeys()
        func claim(_ body: String) async throws -> Claim {
            StubProtocol.script([.json(200, body)])
            return try await client.claim(
                pairingID: pairingID, keys: keys, deviceName: "Test iPhone", mac: mac, join: nil, pushCap: otherToken)
        }
        await #expect(throws: NetError.badResponse("inbox_id")) { _ = try await claim(claimJSON(inbox: "../x")) }
        await #expect(throws: NetError.badResponse("device_token")) {
            _ = try await claim(claimJSON(device: String(deviceToken.dropLast())))
        }
        await #expect(throws: NetError.badResponse("expires_at")) { _ = try await claim(claimJSON(expires: "true")) }
        await #expect(throws: NetError.badResponse("expires_at")) { _ = try await claim(claimJSON(expires: "1.5")) }
        await #expect(throws: NetError.badResponse("json")) { _ = try await claim("[1]") }
        // Unknown fields are ignored.
        let extra = try await claim(claimJSON().dropLast() + ",\"future\":{\"a\":1}}")
        #expect(extra.inboxID == inboxID)

        func view(_ body: String) async throws -> DeviceView {
            StubProtocol.script([.json(200, body)])
            return try await client.deviceView(pairingID: pairingID, deviceToken: deviceToken, wait: 0)
        }
        let longMAC = Base64URL.encode(Data(repeating: 1, count: 64))
        await #expect(throws: NetError.badResponse("confirm_mac")) {
            _ = try await view(
                "{\"state\":\"confirmed\",\"expires_at\":5,\"inbox_id\":\"\(inboxID)\",\"sender_name\":\"a\",\"sender_id\":\"\(senderID)\",\"confirm_mac\":\"\(longMAC)\"}")
        }
        // A confirmed view needs both of its fields; the other states do without them.
        await #expect(throws: NetError.badResponse("confirm_mac")) {
            _ = try await view(
                "{\"state\":\"confirmed\",\"expires_at\":5,\"inbox_id\":\"\(inboxID)\",\"sender_name\":\"a\",\"sender_id\":\"\(senderID)\"}")
        }
        await #expect(throws: NetError.badResponse("sender_id")) {
            _ = try await view(
                "{\"state\":\"confirmed\",\"expires_at\":5,\"inbox_id\":\"\(inboxID)\",\"sender_name\":\"a\",\"confirm_mac\":\"\(macText)\"}")
        }
        let declined = try await view("{\"state\":\"declined\",\"expires_at\":5,\"inbox_id\":\"\(inboxID)\",\"sender_name\":\"a\"}")
        #expect(declined.senderID == nil && declined.confirmMAC == nil)
        await #expect(throws: NetError.badResponse("state")) {
            _ = try await view("{\"state\":\"open\",\"expires_at\":5,\"inbox_id\":\"\(inboxID)\",\"sender_name\":\"a\"}")
        }

        // A decision with a key that is neither std nor strict.
        let stored = try storedJSON(decision: "{\"action_id\":\"approve\",\"decided_at\":5,\"key\":\"maybe\",\"sig_d\":\"x\"}")
        StubProtocol.script([.json(200, stored)])
        await #expect(throws: NetError.badResponse("decision")) {
            _ = try await client.request(inboxID: inboxID, requestID: requestID, deviceToken: deviceToken)
        }

        // 70,000 bytes is over the cap.
        StubProtocol.script([.response(200, body: Data(repeating: 0x20, count: 70_000))])
        await #expect(throws: NetError.badResponse("size")) {
            _ = try await client.pending(inboxID: inboxID, deviceToken: deviceToken)
        }

        // A path parameter that is not an ID sends nothing.
        StubProtocol.script([])
        await #expect(throws: NetError.badResponse("id")) {
            _ = try await client.pending(inboxID: "../x", deviceToken: deviceToken)
        }
        await #expect(throws: NetError.badResponse("id")) {
            try await client.removeSender(inboxID: inboxID, senderID: "a/b", deviceToken: deviceToken)
        }
        await #expect(throws: NetError.badResponse("token")) {
            _ = try await client.pending(inboxID: inboxID, deviceToken: "short")
        }
        #expect(StubProtocol.recorded.isEmpty)
    }

    @Test func errors_carry_codes() async throws {
        let client = try hubClient()
        StubProtocol.script([.json(429, "{\"error\":\"rate_limited\",\"message\":\"slow\"}", headers: ["Retry-After": "8"])])
        await #expect(throws: NetError.status(429, code: "rate_limited", retryAfter: 8)) {
            _ = try await client.pending(inboxID: inboxID, deviceToken: deviceToken)
        }
        StubProtocol.script([.json(503, "upstream is down")])
        await #expect(throws: NetError.status(503, code: "http_503", retryAfter: nil)) {
            _ = try await client.pending(inboxID: inboxID, deviceToken: deviceToken)
        }
        StubProtocol.script([.json(409, "{\"error\":\"Bad Code!\"}", headers: ["Retry-After": "soon"])])
        await #expect(throws: NetError.status(409, code: "http_409", retryAfter: nil)) {
            _ = try await client.pending(inboxID: inboxID, deviceToken: deviceToken)
        }
        // A redirect is signalled by the loading system; the client's delegate must refuse it.
        StubProtocol.script([.redirect(to: "https://evil.example.com/steal")])
        await #expect(throws: NetError.status(302, code: "http_302", retryAfter: nil)) {
            _ = try await client.pending(inboxID: inboxID, deviceToken: deviceToken)
        }
        #expect(StubProtocol.recorded.count == 1)
        StubProtocol.script([.fail(.notConnectedToInternet)])
        await #expect(throws: NetError.unreachable("network error -1009")) {
            _ = try await client.pending(inboxID: inboxID, deviceToken: deviceToken)
        }
        #expect(NetError.status(401, code: "unauthorized", retryAfter: nil).isGone)
        #expect(NetError.status(404, code: "not_found", retryAfter: nil).isGone)
        #expect(!NetError.status(409, code: "expired", retryAfter: nil).isGone)
        #expect(throws: NetError.badURL) { _ = try HubClient(url: "http://hub.example.com") }
        #expect(throws: NetError.badURL) { _ = try RelayClient(url: "https://Hub.example.com/") }
    }

    @Test func calls_have_a_wall_clock_deadline() async throws {
        let client = try hubClient()
        // A byte every 50 ms: the idle timeout never fires, the deadline must.
        StubProtocol.script([.trickle(seconds: 5)])
        let start = Date()
        await #expect(throws: NetError.unreachable("timeout")) {
            _ = try await client.request(inboxID: inboxID, requestID: requestID, deviceToken: deviceToken, timeout: 0.3)
        }
        #expect(Date().timeIntervalSince(start) < 2)

        // The caller's own cancellation is not a timeout.
        StubProtocol.script([.trickle(seconds: 5)])
        let task = Task { try await client.pending(inboxID: inboxID, deviceToken: deviceToken) }
        try await Task.sleep(for: .milliseconds(100))
        task.cancel()
        await #expect(throws: CancellationError.self) { _ = try await task.value }
    }

    @Test func hostile_names_are_cleaned() async throws {
        let client = try hubClient()
        let keys = try publicKeys()
        let hostile = "\\u202ereppiK\\u001b[2J"
        let cleaned = "\u{fffd}reppiK\u{fffd}[2J"
        StubProtocol.script([.json(200, claimJSON(name: hostile))])
        let claim = try await client.claim(
            pairingID: pairingID, keys: keys, deviceName: "Test iPhone", mac: mac, join: nil, pushCap: otherToken)
        #expect(claim.senderName == cleaned)

        StubProtocol.script([
            .json(200, "{\"state\":\"claimed\",\"expires_at\":5,\"inbox_id\":\"\(inboxID)\",\"sender_name\":\"\(hostile)\"}")
        ])
        let view = try await client.deviceView(pairingID: pairingID, deviceToken: deviceToken, wait: 25)
        #expect(view.senderName == cleaned)
        #expect(view.state == "claimed")
        #expect(view.senderID == nil && view.confirmMAC == nil)

        StubProtocol.script([
            .json(200, "{\"senders\":[{\"sender_id\":\"\(senderID)\",\"name\":\"\(hostile)\",\"sig_pub\":\"x\",\"added_at\":1}]}")
        ])
        let senders = try await client.senders(inboxID: inboxID, deviceToken: deviceToken)
        #expect(senders.count == 1)
        #expect(senders[0].senderID == senderID && senders[0].name == cleaned)

        #expect(displayName("  studio mac  ") == "studio mac")
        #expect(displayName("\u{200e}\u{2066}\u{61c}") == "\u{fffd}\u{fffd}\u{fffd}")
        #expect(displayName("a\tb") == "a\u{fffd}b")
        #expect(displayName("  ") == "(no name)")
        #expect(displayName("") == "(no name)")
        #expect(displayName(String(repeating: "a", count: 70)) == String(repeating: "a", count: 64))
        #expect(displayName("\u{85}x\u{7f}") == "\u{fffd}x\u{fffd}")
    }

    @Test func hub_calls_use_the_wire_contract() async throws {
        let client = try hubClient()
        let keys = try publicKeys()
        let enc = Base64URL.encode(keys.kem.sec1)
        let ct = Base64URL.encode(Data(repeating: 7, count: 40))

        // H4: 40 s timeout, wait in the query, token in the header only.
        StubProtocol.script([
            .json(200, "{\"state\":\"confirmed\",\"expires_at\":5,\"inbox_id\":\"\(inboxID)\",\"sender_name\":\"a\",\"sender_id\":\"\(senderID)\",\"confirm_mac\":\"\(macText)\"}")
        ])
        let view = try await client.deviceView(pairingID: pairingID, deviceToken: deviceToken, wait: 25)
        #expect(view.confirmMAC == mac && view.senderID == senderID && view.inboxID == inboxID && view.expiresAt == 5)
        var sent = try #require(StubProtocol.recorded.first)
        #expect(sent.method == "GET" && sent.timeout == 40)
        #expect(sent.url == "\(hub)/v1/pairings/\(pairingID)?wait=25")
        #expect(sent.header("Authorization") == "Bearer \(deviceToken)")
        StubProtocol.script([])
        await #expect(throws: NetError.badResponse("wait")) {
            _ = try await client.deviceView(pairingID: pairingID, deviceToken: deviceToken, wait: 26)
        }

        // H6
        StubProtocol.script([.response(204)])
        try await client.decline(pairingID: pairingID, deviceToken: deviceToken)
        sent = try #require(StubProtocol.recorded.first)
        #expect(sent.method == "POST" && sent.url == "\(hub)/v1/pairings/\(pairingID)/decline" && sent.body.isEmpty)

        // H8
        StubProtocol.script([
            .json(200, "{\"requests\":[{\"request_id\":\"\(requestID)\",\"sender_id\":\"\(senderID)\",\"kind\":\"approval\",\"created_at\":1,\"expires_at\":2,\"state\":\"pending\"}]}")
        ])
        let pending = try await client.pending(inboxID: inboxID, deviceToken: deviceToken)
        #expect(pending.count == 1 && pending[0].requestID == requestID && pending[0].kind == .approval)
        #expect(pending[0].state == "pending" && pending[0].cancelReason == nil)
        #expect(StubProtocol.recorded[0].url == "\(hub)/v1/inboxes/\(inboxID)/requests")

        // H9, with a decision and a custom timeout.
        let decision = "{\"action_id\":\"approve\",\"decided_at\":9,\"key\":\"strict\",\"sig_d\":\"abc\"}"
        StubProtocol.script([.json(200, try storedJSON(enc: enc, ct: ct, decision: decision, state: "decided"))])
        let stored = try await client.request(inboxID: inboxID, requestID: requestID, deviceToken: deviceToken, timeout: 10)
        #expect(stored.meta.state == "decided" && stored.enc == keys.kem.sec1 && stored.ct.count == 40)
        #expect(stored.decision == DecisionWire(actionID: "approve", decidedAt: 9, key: .strict, sigD: "abc"))
        sent = try #require(StubProtocol.recorded.first)
        #expect(sent.url == "\(hub)/v1/inboxes/\(inboxID)/requests/\(requestID)" && sent.timeout == 10)

        // H10
        let wire = DecisionWire(actionID: "deny", decidedAt: 9, key: .std, sigD: "abc")
        StubProtocol.script([.json(200, "{\"state\":\"decided\"}")])
        try await client.decide(inboxID: inboxID, requestID: requestID, deviceToken: deviceToken, wire: wire)
        sent = try #require(StubProtocol.recorded.first)
        #expect(sent.method == "POST" && sent.url == "\(hub)/v1/inboxes/\(inboxID)/requests/\(requestID)/decision")
        #expect(sent.body == wire.json())
        StubProtocol.script([.json(200, "{\"state\":\"nope\"}")])
        await #expect(throws: NetError.badResponse("state")) {
            try await client.decide(inboxID: inboxID, requestID: requestID, deviceToken: deviceToken, wire: wire)
        }

        // H13, H15, H16
        StubProtocol.script([.response(204)])
        try await client.setPushCap(inboxID: inboxID, deviceToken: deviceToken, pushCap: otherToken)
        sent = try #require(StubProtocol.recorded.first)
        #expect(sent.method == "PUT" && sent.url == "\(hub)/v1/inboxes/\(inboxID)/device")
        #expect(sent.bodyText == "{\"push_cap\":\"\(otherToken)\"}")
        StubProtocol.script([.response(204)])
        try await client.removeSender(inboxID: inboxID, senderID: senderID, deviceToken: deviceToken)
        sent = try #require(StubProtocol.recorded.first)
        #expect(sent.method == "DELETE" && sent.url == "\(hub)/v1/inboxes/\(inboxID)/senders/\(senderID)")
        StubProtocol.script([.response(204)])
        try await client.deleteInbox(inboxID: inboxID, deviceToken: deviceToken)
        sent = try #require(StubProtocol.recorded.first)
        #expect(sent.method == "DELETE" && sent.url == "\(hub)/v1/inboxes/\(inboxID)")

        // A 200 where 204 is expected is not trusted.
        StubProtocol.script([.json(200, "{}")])
        await #expect(throws: NetError.badResponse("status")) {
            try await client.deleteInbox(inboxID: inboxID, deviceToken: deviceToken)
        }
    }

    @Test func relay_calls() async throws {
        let client = try relayClient()
        let apns = String(repeating: "ab", count: 32)
        let secret = token(11)
        let cap = token(12)
        let capID = String(repeating: "0f", count: 32)

        StubProtocol.script([.json(201, "{\"device_secret\":\"\(secret)\"}")])
        #expect(try await client.register(apnsToken: apns, env: "sandbox") == secret)
        var sent = try #require(StubProtocol.recorded.first)
        #expect(sent.method == "POST" && sent.url == "\(relay)/v1/devices" && sent.header("Authorization") == nil)
        #expect(sent.bodyText == "{\"apns_token\":\"\(apns)\",\"env\":\"sandbox\"}")

        StubProtocol.script([.response(204)])
        try await client.update(secret: secret, apnsToken: apns, env: "production")
        sent = try #require(StubProtocol.recorded.first)
        #expect(sent.method == "PUT" && sent.url == "\(relay)/v1/devices" && sent.header("Authorization") == "Bearer \(secret)")
        #expect(sent.bodyText == "{\"apns_token\":\"\(apns)\",\"env\":\"production\"}")

        StubProtocol.script([.response(204)])
        try await client.remove(secret: secret)
        sent = try #require(StubProtocol.recorded.first)
        #expect(sent.method == "DELETE" && sent.url == "\(relay)/v1/devices" && sent.header("Authorization") == "Bearer \(secret)")
        #expect(sent.body.isEmpty)

        StubProtocol.script([.json(201, "{\"push_cap\":\"\(cap)\",\"cap_id\":\"\(capID)\"}")])
        let made = try await client.newCap(secret: secret)
        #expect(made.cap == cap && made.capID == capID)
        sent = try #require(StubProtocol.recorded.first)
        #expect(sent.method == "POST" && sent.url == "\(relay)/v1/caps" && sent.header("Authorization") == "Bearer \(secret)")
        #expect(!sent.url.contains(secret) && !sent.bodyText.contains(secret))

        StubProtocol.script([.response(204)])
        try await client.revokeCap(secret: secret, capID: capID)
        sent = try #require(StubProtocol.recorded.first)
        #expect(sent.method == "DELETE" && sent.url == "\(relay)/v1/caps/\(capID)")

        // Validation, in and out.
        StubProtocol.script([.json(201, "{\"device_secret\":\"short\"}")])
        await #expect(throws: NetError.badResponse("device_secret")) {
            _ = try await client.register(apnsToken: apns, env: "sandbox")
        }
        StubProtocol.script([.json(201, "{\"push_cap\":\"\(cap)\",\"cap_id\":\"\(capID.uppercased())\"}")])
        await #expect(throws: NetError.badResponse("cap_id")) { _ = try await client.newCap(secret: secret) }
        StubProtocol.script([.json(201, "{\"push_cap\":\"nope\",\"cap_id\":\"\(capID)\"}")])
        await #expect(throws: NetError.badResponse("push_cap")) { _ = try await client.newCap(secret: secret) }
        StubProtocol.script([])
        await #expect(throws: NetError.badResponse("id")) { try await client.revokeCap(secret: secret, capID: "../x") }
        await #expect(throws: NetError.badResponse("env")) { _ = try await client.register(apnsToken: apns, env: "dev") }
        await #expect(throws: NetError.badResponse("apns_token")) { _ = try await client.register(apnsToken: "zz", env: "sandbox") }
        #expect(StubProtocol.recorded.isEmpty)

        StubProtocol.script([.json(409, "{\"error\":\"too_many_caps\"}")])
        await #expect(throws: NetError.status(409, code: "too_many_caps", retryAfter: nil)) {
            _ = try await client.newCap(secret: secret)
        }
    }
}
}

private func storedJSON(
    enc: String? = nil, ct: String? = nil, decision: String? = nil, state: String = "pending"
) throws -> String {
    let encText = try enc ?? Base64URL.encode(
        KemPublicKey(sec1: P256.KeyAgreement.PrivateKey().publicKey.x963Representation).sec1)
    let ctText = ct ?? Base64URL.encode(Data(repeating: 7, count: 32))
    let decisionPart = decision.map { ",\"decision\":\($0)" } ?? ""
    return "{\"request_id\":\"\(requestID)\",\"sender_id\":\"\(senderID)\",\"kind\":\"approval\",\"created_at\":1,"
        + "\"expires_at\":2,\"state\":\"\(state)\",\"enc\":\"\(encText)\",\"ct\":\"\(ctText)\"\(decisionPart)}"
}
