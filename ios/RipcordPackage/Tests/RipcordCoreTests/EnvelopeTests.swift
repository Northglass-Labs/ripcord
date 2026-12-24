import Foundation
import Testing
@testable import RipcordCore

@Suite struct EnvelopeTests {
    private struct Vector {
        let root: [String: Any]
        var valid: [String: Any] { root["valid"] as! [String: Any] }
        var invalid: [[String: Any]] { root["invalid"] as! [[String: Any]] }
        func hex(_ key: String, in d: [String: Any]) -> Data { hexData(d[key] as! String) }
        var decryptor: SoftwareDecryptor { try! SoftwareDecryptor(raw: hexData(root["recipient_kem_sk"] as! String)) }
        var sender: SigningPublicKey { try! SigningPublicKey(sec1: hexData(root["sender_sig_pub"] as! String)) }
    }

    private func load() throws -> Vector {
        Vector(root: try #require(JSONSerialization.jsonObject(with: vectorFile("hpke-envelope.json")) as? [String: Any]))
    }

    private func context(_ d: [String: Any]) -> CardContext {
        CardContext(
            inboxID: d["inbox_id"] as! String, senderID: d["sender_id"] as! String,
            requestID: d["request_id"] as! String, expiresAt: (d["expires_at"] as! NSNumber).uint64Value)
    }

    @Test func receiver_procedure_vectors() throws {
        let v = try load()
        let valid = v.valid
        let ctx = context(valid)
        let cardBytes = Data((valid["card"] as! String).utf8)
        let signature = v.hex("card_signature", in: valid)

        #expect(try v.decryptor.publicKey == KemPublicKey(sec1: hexData(v.root["recipient_kem_pub"] as! String)))
        #expect(cardInfo(inboxID: ctx.inboxID, senderID: ctx.senderID) == v.hex("info", in: valid))
        #expect(cardAAD(requestID: ctx.requestID, expiresAt: ctx.expiresAt) == v.hex("aad", in: valid))
        #expect(msg([.bytes(cardBytes), .bytes(signature)]) == v.hex("plaintext", in: valid))

        let now = (valid["now"] as! NSNumber).uint64Value
        let opened = try openCard(
            decryptor: v.decryptor, sender: v.sender, context: ctx,
            enc: v.hex("enc", in: valid), ct: v.hex("ct", in: valid), now: now)
        #expect(opened.bytes == cardBytes)
        #expect(opened.hash == sha256(cardBytes))
        #expect(opened.card == (try Card.parse(cardBytes)))

        let expected: [String: RipcordError] = [
            "sender ID relabelled": .decryptFailed,
            "inbox ID relabelled": .decryptFailed,
            "expires_at changed by 60 in the metadata": .decryptFailed,
            "request ID changed in the metadata": .decryptFailed,
            "last ct byte flipped": .decryptFailed,
            "enc taken from another seal": .decryptFailed,
            "plaintext has one field": .malformed("frame"),
            "card signed by an unpaired key": .badSignature,
            "card request ID differs from the metadata": .envelopeMismatch("request_id"),
            "opened one second after expiry": .expired,
        ]
        let reasons: [String: String] = [
            "decrypt": "decrypt", "frame": "frame", "signature": "signature", "mismatch": "mismatch", "expired": "expired",
        ]
        #expect(v.invalid.count == expected.count)
        for c in v.invalid {
            let name = c["name"] as! String
            let want = try #require(expected[name], "unlisted vector case: \(name)")
            #expect(reasons[c["reason"] as! String] != nil, Comment(rawValue: name))
            #expect(cardInfo(inboxID: c["inbox_id"] as! String, senderID: c["sender_id"] as! String) == v.hex("info", in: c))
            #expect(cardAAD(requestID: c["request_id"] as! String, expiresAt: (c["expires_at"] as! NSNumber).uint64Value) == v.hex("aad", in: c))
            let nowAt = (c["now"] as! NSNumber).uint64Value
            #expect(throws: want, Comment(rawValue: name)) {
                try openCard(
                    decryptor: v.decryptor, sender: v.sender, context: context(c),
                    enc: v.hex("enc", in: c), ct: v.hex("ct", in: c), now: nowAt)
            }
        }
    }

    @Test func expiry_is_inclusive() throws {
        let v = try load()
        let valid = v.valid
        let ctx = context(valid)
        let at = ctx.expiresAt
        let opened = try openCard(
            decryptor: v.decryptor, sender: v.sender, context: ctx,
            enc: v.hex("enc", in: valid), ct: v.hex("ct", in: valid), now: at)
        #expect(opened.card.expiresAt == at)
        #expect(throws: RipcordError.expired) {
            try openCard(
                decryptor: v.decryptor, sender: v.sender, context: ctx,
                enc: v.hex("enc", in: valid), ct: v.hex("ct", in: valid), now: at + 1)
        }
    }

    @Test func malformed_enc_is_decrypt_failed() throws {
        let v = try load()
        let valid = v.valid
        #expect(throws: RipcordError.decryptFailed) {
            try openCard(
                decryptor: v.decryptor, sender: v.sender, context: context(valid),
                enc: Data([4, 1, 2]), ct: v.hex("ct", in: valid), now: 1)
        }
    }
}
