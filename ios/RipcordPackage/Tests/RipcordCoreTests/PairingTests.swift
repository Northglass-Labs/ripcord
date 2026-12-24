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

@Suite struct PairingTests {
    @Test func pairing_vectors() throws {
        let v = try #require(JSONSerialization.jsonObject(with: vectorFile("pairing.json")) as? [String: Any])
        func string(_ key: String) throws -> String { try #require(v[key] as? String) }
        let sender = try SigningPublicKey(sec1: hex(try string("sender_sig_pub")))
        let device = DevicePublicKeys(
            sig: try SigningPublicKey(sec1: hex(try string("device_sig_pub"))),
            sigStrict: try SigningPublicKey(sec1: hex(try string("device_sig_strict_pub"))),
            kem: try KemPublicKey(sec1: hex(try string("device_kem_pub"))))
        let secret = hex(try string("pairing_secret"))

        let t = transcript(pairingID: try string("pairing_id"), hub: try string("hub_url"), sender: sender, device: device)
        #expect(t.count == 338)
        #expect(t == hex(try string("transcript")))
        #expect(pairingMAC(secret: secret, transcript: t) == hex(try string("pairing_mac")))
        #expect(pairingCode(transcript: t) == (try string("code")))

        let confirm = hex(try string("confirm_mac"))
        try verifyConfirmMAC(secret: secret, transcript: t, mac: confirm)
        var flipped = confirm; flipped[0] ^= 1
        #expect(throws: RipcordError.badMAC) { try verifyConfirmMAC(secret: secret, transcript: t, mac: flipped) }
        #expect(throws: RipcordError.badMAC) { try verifyConfirmMAC(secret: secret, transcript: t, mac: confirm.dropLast()) }
        // The pairing MAC is not the confirm MAC.
        #expect(throws: RipcordError.badMAC) {
            try verifyConfirmMAC(secret: secret, transcript: t, mac: pairingMAC(secret: secret, transcript: t))
        }

        let invite = try Invite.parse(try string("invite_uri"))
        #expect(invite.hub == (try string("hub_url")))
        #expect(invite.pairingID == (try string("pairing_id")))
        #expect(invite.secret == secret)
        #expect(invite.sender == sender)

        for entry in try #require(v["other_valid_invite_uris"] as? [[String: String]]) {
            #expect(throws: Never.self, "\(entry["name"] ?? "?")") { try Invite.parse(entry["uri"]!) }
        }
        // Every vector's exact error, from SPEC section 4.2; a vector missing here fails the test.
        let expectedErrors: [String: RipcordError] = [
            "version 2": .unsupportedVersion,
            "spk missing": .malformed("uri"),  // check 5
            "p repeated": .malformed("uri"),  // check 3
            "extra parameter": .malformed("uri"),  // check 5
            "wrong scheme": .malformed("uri"),
            "wrong host": .malformed("uri"),
            "fragment": .malformed("uri"),
            "percent-encoding": .malformed("uri"),
            "empty string": .malformed("uri"),
            "hub over plain http": .malformed("hub"),
            "hub with path": .malformed("hub"),
            "hub with trailing slash": .malformed("hub"),
            "hub with uppercase": .malformed("hub"),
            "hub with port 0": .malformed("hub"),
            "p with a dot": .malformed("p"),
            "s with padding": .malformed("s"),
            "s of 31 bytes": .malformed("s"),
            "spk not base64url": .malformed("spk"),
            "spk compressed": .invalidKey,
            "spk off the curve": .invalidKey,
        ]
        let invalid = try #require(v["invalid_invite_uris"] as? [[String: String]])
        #expect(invalid.count == expectedErrors.count)
        for entry in invalid {
            let name = entry["name"] ?? "?"
            guard let expected = expectedErrors[name] else {
                Issue.record("\(name): no expected error in the table")
                continue
            }
            // The vector's coarse reason must agree with the exact error.
            switch entry["reason"] {
            case "version": #expect(expected == .unsupportedVersion, "\(name)")
            case "key": #expect(expected == .invalidKey, "\(name)")
            case "malformed": if case .malformed = expected {} else { Issue.record("\(name): reason mismatch") }
            default: Issue.record("\(name): unmapped reason \(entry["reason"] ?? "nil")")
            }
            do {
                _ = try Invite.parse(entry["uri"]!)
                Issue.record("\(name): parsed")
            } catch {
                #expect(error as? RipcordError == expected, "\(name): got \(error)")
            }
        }
    }

    @Test func invite_reasons_follow_the_spec() throws {
        let secret = Base64URL.encode(Data(0..<32))  // the vector secret, bytes 00 01 ... 1f
        let spk = "BDSUeLbTqaI6EXGN03Cz_FP3o3OPkzZwPHV4SLHmLDt5YZhr1NFyUR9F7QKE5dWN3c8slhFqMM-QRPTZEqyYy3k"
        func uri(v: String = "1", hub: String = "https://hub.example.com", p: String = "pairing-0001",
                 s: String? = nil, spk: String? = nil) -> String {
            "ripcord://pair?v=\(v)&hub=\(hub)&p=\(p)&s=\(s ?? secret)&spk=\(spk ?? "")"
        }
        let goodSPK = spk
        func parse(_ text: String) -> RipcordError? {
            do { _ = try Invite.parse(text); return nil } catch { return error as? RipcordError }
        }
        #expect(parse(uri(spk: goodSPK)) == nil)
        #expect(parse(uri(hub: "http://hub.example.com", spk: goodSPK)) == .malformed("hub"))
        #expect(parse(uri(p: "a.b", spk: goodSPK)) == .malformed("p"))
        #expect(parse(uri(s: "AAAA", spk: goodSPK)) == .malformed("s"))
        #expect(parse(uri(spk: "!!!!")) == .malformed("spk"))
        #expect(parse(uri(spk: "A2D-1LolqRfvBoSb4pu2EYq1aZjjCM5qDpFzO8TRBLF4")) == .invalidKey)
        #expect(parse(uri(v: "2", spk: goodSPK)) == .unsupportedVersion)
        #expect(parse("ripcord://pair?v=1&hub=a b") == .malformed("uri"))
        #expect(parse("ripcord://pair?v=1&&hub=x") == .malformed("uri"))
        #expect(parse("ripcord://pair?v=1&hub=") == .malformed("uri"))
        // Combining marks must not hide a forbidden character or a separator (scalars, not Characters).
        #expect(parse(uri(hub: "https://hub.example.com+\u{301}", spk: goodSPK)) == .malformed("uri"))
        #expect(parse(uri(p: "pairing-0001#\u{301}", spk: goodSPK)) == .malformed("uri"))
        #expect(parse(uri(s: "\(secret)%\u{301}", spk: goodSPK)) == .malformed("uri"))
        #expect(parse(uri(spk: goodSPK) + "\u{301}") == .malformed("spk"))
        #expect(parse(uri(spk: goodSPK).replacingOccurrences(of: "&p=", with: "\u{301}&p=")) == .malformed("hub"))
        #expect(parse("ripcord://pair?\u{301}v=1") == .malformed("uri"))
        // Step 3 (empty value) comes before step 4 (version).
        #expect(parse("ripcord://pair?v=&hub=x") == .malformed("uri"))
    }

    @Test func canonical_hub_urls() {
        for ok in ["https://hub.example.com", "https://hub.example.com:8443", "http://localhost", "http://localhost:8787",
                   "http://127.0.0.1:8787", "https://a", "https://a-b.c1.example:65535"] {
            #expect(isCanonicalHubURL(ok), "\(ok)")
        }
        for bad in ["", "https://", "http://hub.example.com", "https://Hub.example.com", "https://hub.example.com/",
                    "https://hub.example.com/x", "https://hub.example.com:0", "https://hub.example.com:08",
                    "https://hub.example.com:65536", "https://hub.example.com:", "https://u@hub.example.com",
                    "https://hub.example.com?x=1", "https://-a.example.com", "https://a-.example.com",
                    "https://a..example.com", "https://[::1]", "ftp://hub.example.com", "http://localhost:0",
                    "https://" + String(repeating: "a", count: 64) + ".com", "http://127.0.0.2"] {
            #expect(!isCanonicalHubURL(bad), "\(bad)")
        }
        #expect(isCanonicalHubURL("https://" + String(repeating: "a", count: 63) + ".com"))
    }
}
