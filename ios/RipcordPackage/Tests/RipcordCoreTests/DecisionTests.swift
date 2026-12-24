import CryptoKit
import Foundation
import Testing
@testable import RipcordCore

private func vectors() throws -> [String: Any] {
    try #require(JSONSerialization.jsonObject(with: vectorFile("decision.json")) as? [String: Any])
}

private func text(_ dict: [String: Any], _ key: String) throws -> String {
    try #require(dict[key] as? String, "missing \(key)")
}

private struct Fixture {
    let inboxID: String
    let senderID: String
    let cards: [String: OpenedCard]
    let device: DevicePublicKeys
    let std: SoftwareSigner
    let strict: SoftwareSigner

    init() throws {
        let v = try vectors()
        inboxID = try text(v, "inbox_id")
        senderID = try text(v, "sender_id")
        let raw = try #require(v["cards"] as? [String: String])
        var opened: [String: OpenedCard] = [:]
        for (name, text) in raw {
            let bytes = Data(text.utf8)
            opened[name] = OpenedCard(card: try Card.parse(bytes), bytes: bytes, hash: sha256(bytes))
        }
        cards = opened
        std = try SoftwareSigner(raw: hexData(try text(v, "device_sig_sk")))
        strict = try SoftwareSigner(raw: hexData(try text(v, "device_sig_strict_sk")))
        // The KEM key is not used by decisions; any valid one will do.
        device = DevicePublicKeys(sig: std.publicKey, sigStrict: strict.publicKey, kem: SoftwareDecryptor().publicKey)
    }

    func card(_ name: String) throws -> OpenedCard { try #require(cards[name]) }
}

@Suite struct DecisionTests {
    @Test func decision_vectors() throws {
        let f = try Fixture()
        let v = try vectors()
        let valid = try #require(v["valid"] as? [[String: Any]])
        let invalid = try #require(v["invalid"] as? [[String: Any]])
        #expect(valid.count == 4)
        #expect(invalid.count == 11)

        for c in valid {
            let name = try text(c, "name")
            let card = try f.card(try text(c, "card"))
            let action = try text(c, "action_id")
            let decidedAt = try #require(c["decided_at"] as? UInt64)
            let kind = try #require(KeyKind(rawValue: text(c, "key")))
            let message = decisionMessage(
                inboxID: f.inboxID, senderID: f.senderID, card: card, actionID: action, decidedAt: decidedAt)
            #expect(message == hexData(try text(c, "decision_message")), "\(name)")

            // The vector's own signature parses and verifies.
            let wire = try DecisionWire.parse(Data(try text(c, "decision_json").utf8))
            #expect(wire.json() == Data(try text(c, "decision_json").utf8), "\(name)")
            let approved = try verifyDecision(
                device: f.device, inboxID: f.inboxID, senderID: f.senderID, card: card, wire: wire)
            #expect(approved == (c["approved"] as? Bool), "\(name)")

            // A fresh signature differs in bytes (randomized) but verifies.
            let signer = kind == .std ? f.std : f.strict
            let fresh = try signDecision(
                signer, kind: kind, inboxID: f.inboxID, senderID: f.senderID, card: card,
                actionID: action, decidedAt: decidedAt)
            #expect(fresh.actionID == action && fresh.decidedAt == decidedAt && fresh.key == kind)
            let freshApproved = try verifyDecision(
                device: f.device, inboxID: f.inboxID, senderID: f.senderID, card: card, wire: fresh)
            #expect(freshApproved == (c["approved"] as? Bool), "\(name)")
            // json() of the fresh wire parses back to itself.
            #expect(try DecisionWire.parse(fresh.json()) == fresh)
        }

        // Exact error per invalid case; an unlisted name fails the test.
        let expected: [String: RipcordError] = [
            "standard key on a biometric card": .wrongKeyForAuth,
            "action the card does not have": .unknownAction,
            "approve on a notice": .unknownAction,
            "decided one second after expiry": .decidedAfterExpiry,
            "deny re-labelled approve after signing": .badSignature,
            "decided_at changed by one second": .badSignature,
            "signed over the biometric card, sent for the unlock card": .badSignature,
            "signed by the sender key": .badSignature,
            "key changed from std to strict after signing": .badSignature,
            "sig_d is not base64url": .malformed("sig_d"),
            "sig_d is 63 bytes": .malformed("sig_d"),
        ]
        for c in invalid {
            let name = try text(c, "name")
            let want = try #require(expected[name], "unlisted invalid case: \(name)")
            let card = try f.card(try text(c, "card"))
            let wire = try DecisionWire.parse(Data(try text(c, "decision_json").utf8))
            #expect(throws: want, "\(name)") {
                try verifyDecision(
                    device: f.device, inboxID: f.inboxID, senderID: f.senderID, card: card, wire: wire)
            }
        }
    }

    @Test func verification_follows_the_spec_order() throws {
        let f = try Fixture()
        let bio = try f.card("biometric")
        let junk = "not base64url!"
        // Wrong key beats late and malformed.
        var wire = DecisionWire(actionID: "approve", decidedAt: bio.card.expiresAt + 5, key: .std, sigD: junk)
        #expect(throws: RipcordError.wrongKeyForAuth) {
            try verifyDecision(device: f.device, inboxID: f.inboxID, senderID: f.senderID, card: bio, wire: wire)
        }
        // Unknown action beats wrong key.
        wire = DecisionWire(actionID: "maybe", decidedAt: 1, key: .std, sigD: junk)
        #expect(throws: RipcordError.unknownAction) {
            try verifyDecision(device: f.device, inboxID: f.inboxID, senderID: f.senderID, card: bio, wire: wire)
        }
        // Late beats malformed.
        wire = DecisionWire(actionID: "approve", decidedAt: bio.card.expiresAt + 1, key: .strict, sigD: junk)
        #expect(throws: RipcordError.decidedAfterExpiry) {
            try verifyDecision(device: f.device, inboxID: f.inboxID, senderID: f.senderID, card: bio, wire: wire)
        }
        // Equal to expiry is valid.
        let ok = try signDecision(
            f.strict, kind: .strict, inboxID: f.inboxID, senderID: f.senderID, card: bio,
            actionID: "deny", decidedAt: bio.card.expiresAt)
        let approved = try verifyDecision(
            device: f.device, inboxID: f.inboxID, senderID: f.senderID, card: bio, wire: ok)
        #expect(approved == false)
    }

    @Test func parse_is_strict() throws {
        let sig = String(repeating: "A", count: 86)
        func parse(_ text: String) throws -> DecisionWire { try DecisionWire.parse(Data(text.utf8)) }
        let good = "{\"action_id\":\"approve\",\"decided_at\":5,\"key\":\"std\",\"sig_d\":\"\(sig)\"}"
        let wire = try parse(good)
        #expect(wire == DecisionWire(actionID: "approve", decidedAt: 5, key: .std, sigD: sig))
        #expect(wire.json() == Data(good.utf8))
        // Key order on the wire does not matter to the parser.
        _ = try parse("{\"sig_d\":\"\(sig)\",\"key\":\"strict\",\"decided_at\":5,\"action_id\":\"deny\"}")

        // Unknown fields are ignored (SPEC section 8); the four known fields still round-trip.
        let extra = "{\"action_id\":\"approve\",\"decided_at\":5,\"key\":\"std\",\"sig_d\":\"\(sig)\",\"extra\":{\"n\":1}}"
        let tolerant = try parse(extra)
        #expect(tolerant == wire)
        #expect(tolerant.json() == Data(good.utf8))

        let bad = [
            "{\"action_id\":\"approve\",\"decided_at\":true,\"key\":\"std\",\"sig_d\":\"\(sig)\"}",
            "{\"action_id\":\"approve\",\"decided_at\":\"5\",\"key\":\"std\",\"sig_d\":\"\(sig)\"}",
            "{\"action_id\":\"approve\",\"decided_at\":5.5,\"key\":\"std\",\"sig_d\":\"\(sig)\"}",
            "{\"action_id\":\"approve\",\"decided_at\":-1,\"key\":\"std\",\"sig_d\":\"\(sig)\"}",
            "{\"action_id\":\"approve\",\"decided_at\":5,\"key\":\"weak\",\"sig_d\":\"\(sig)\"}",
            "{\"action_id\":7,\"decided_at\":5,\"key\":\"std\",\"sig_d\":\"\(sig)\"}",
            "{\"action_id\":\"approve\",\"decided_at\":5,\"key\":\"std\"}",
            "{\"action_id\":\"approve\",\"decided_at\":5,\"key\":\"std\",\"sig_d\":null}",
            "[1,2]", "not json", "",
        ]
        for text in bad {
            #expect(throws: RipcordError.malformed("decision"), "\(text)") { try parse(text) }
        }
    }

    @Test func json_escapes_the_action_id() {
        let wire = DecisionWire(actionID: "a\"b\\c/d", decidedAt: 1, key: .strict, sigD: "x")
        #expect(String(decoding: wire.json(), as: UTF8.self)
            == "{\"action_id\":\"a\\\"b\\\\c/d\",\"decided_at\":1,\"key\":\"strict\",\"sig_d\":\"x\"}")
        #expect((try? DecisionWire.parse(wire.json())) == wire)
    }
}
