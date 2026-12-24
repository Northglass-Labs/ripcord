import CryptoKit
import Foundation
import Testing
@testable import RipcordCore

private func hex(_ text: String) -> Data {
    var data = Data()
    var index = text.startIndex
    while index < text.endIndex {
        let next = text.index(index, offsetBy: 2)
        data.append(UInt8(text[index..<next], radix: 16)!)
        index = next
    }
    return data
}

/// The order of the P-256 group, big-endian.
private let curveOrder = hex("ffffffff00000000ffffffffffffffffbce6faada7179e84f3b9cac2fc632551")

private func json(_ name: String) throws -> [String: Any] {
    try #require(JSONSerialization.jsonObject(with: vectorFile(name)) as? [String: Any])
}

@Suite struct KeyTests {
    @Test func keys_are_strict() throws {
        let pairing = try json("pairing.json")
        for field in ["sender_sig_pub", "device_sig_pub", "device_sig_strict_pub", "device_kem_pub"] {
            let bytes = hex(try #require(pairing[field] as? String))
            #expect(try SigningPublicKey(sec1: bytes).sec1 == bytes)
            #expect(try KemPublicKey(sec1: bytes).sec1 == bytes)
        }
        let good = hex(try #require(pairing["sender_sig_pub"] as? String))
        var compressed = Data([0x02]); compressed.append(good[1..<33])
        #expect(compressed.count == 33)
        var wrongPrefix = good; wrongPrefix[0] = 0x05
        // The off-curve point comes from the invite vectors.
        let invalid = try #require(pairing["invalid_invite_uris"] as? [[String: Any]])
        let offCurve = try #require(invalid.first { ($0["name"] as? String) == "spk off the curve" })
        let uri = try #require(offCurve["uri"] as? String)
        let spk = try #require(uri.components(separatedBy: "&spk=").last)
        let offCurveBytes = try Base64URL.decode(spk)
        #expect(offCurveBytes.count == 65)
        for bad in [compressed, wrongPrefix, offCurveBytes, Data(), good.prefix(64)] {
            #expect(throws: RipcordError.invalidKey) { try SigningPublicKey(sec1: Data(bad)) }
            #expect(throws: RipcordError.invalidKey) { try KemPublicKey(sec1: Data(bad)) }
        }
    }

    @Test func signatures_are_strict() throws {
        let vector = try json("card-signature.json")
        let key = try SigningPublicKey(sec1: hex(try #require(vector["sender_sig_pub"] as? String)))
        let message = hex(try #require(vector["signing_message"] as? String))
        let signature = hex(try #require(vector["signature"] as? String))
        #expect(key.isValid(try Signature(raw: signature), for: message))
        #expect(!key.isValid(try Signature(raw: signature), for: message + [0]))

        let others = try #require(vector["also_valid_signatures"] as? [[String: Any]])
        #expect(!others.isEmpty)
        for other in others {
            let raw = hex(try #require(other["signature"] as? String))
            #expect(key.isValid(try Signature(raw: raw), for: message))
        }

        let r = signature.prefix(32), s = signature.suffix(32)
        let bad: [Data] = [
            signature.prefix(63), signature + [0],
            Data(repeating: 0, count: 32) + s,  // r = 0
            r + Data(repeating: 0, count: 32),  // s = 0
            r + curveOrder,  // s = n
            curveOrder + s,  // r = n
        ]
        for raw in bad {
            #expect(throws: RipcordError.malformed("signature")) { try Signature(raw: raw) }
        }
    }

    @Test func software_keys_round_trip() throws {
        let message = Data("round trip".utf8)
        let signer = SoftwareSigner()
        #expect(signer.publicKey.isValid(try signer.sign(message), for: message))
        let restored = try SoftwareSigner(raw: signer.raw)
        #expect(restored.publicKey == signer.publicKey)
        #expect(signer.publicKey.isValid(try restored.sign(message), for: message))
        #expect(throws: RipcordError.invalidKey) { try SoftwareSigner(raw: Data(count: 32)) }
        #expect(throws: RipcordError.invalidKey) { try SoftwareSigner(raw: Data(count: 31)) }

        let decryptor = SoftwareDecryptor()
        let again = try SoftwareDecryptor(raw: decryptor.raw)
        #expect(again.publicKey == decryptor.publicKey)
        #expect(throws: RipcordError.invalidKey) { try SoftwareDecryptor(raw: Data(count: 32)) }
    }

    @Test func software_decryptor_opens_the_hpke_vector() throws {
        let vector = try json("hpke-envelope.json")
        let valid = try #require(vector["valid"] as? [String: Any])
        let decryptor = try SoftwareDecryptor(raw: hex(try #require(vector["recipient_kem_sk"] as? String)))
        #expect(decryptor.publicKey.sec1 == hex(try #require(vector["recipient_kem_pub"] as? String)))
        func field(_ name: String) throws -> Data { hex(try #require(valid[name] as? String)) }
        let plain = try decryptor.open(enc: field("enc"), ct: field("ct"), info: field("info"), aad: field("aad"))
        #expect(plain == (try field("plaintext")))
        var tampered = try field("ct"); tampered[0] ^= 1
        #expect(throws: RipcordError.decryptFailed) {
            try decryptor.open(enc: field("enc"), ct: tampered, info: field("info"), aad: field("aad"))
        }
    }
}
