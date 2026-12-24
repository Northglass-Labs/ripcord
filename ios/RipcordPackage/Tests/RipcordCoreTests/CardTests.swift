import Foundation
import Testing
@testable import RipcordCore

func hexData(_ text: String) -> Data {
    var data = Data()
    var index = text.startIndex
    while index < text.endIndex {
        let next = text.index(index, offsetBy: 2)
        data.append(UInt8(text[index..<next], radix: 16)!)
        index = next
    }
    return data
}

private func json(_ name: String) throws -> [String: Any] {
    try #require(JSONSerialization.jsonObject(with: vectorFile(name)) as? [String: Any])
}

@Suite struct CardTests {
    @Test func card_validation_vectors() throws {
        let v = try json("card-validation.json")
        let cases = try #require(v["cases"] as? [[String: Any]])
        #expect(cases.count == 24)
        // Exact error per invalid case; an unlisted name fails the test.
        let expected: [String: RipcordError] = [
            "version 2": .unsupportedVersion,
            "v is a string": .invalidCard("json"),
            "title missing": .invalidCard("json"),
            "unknown kind": .invalidCard("json"),
            "unknown severity": .invalidCard("json"),
            "not JSON": .invalidCard("json"),
            "request_id of 15 bytes": .invalidCard("request_id"),
            "request_id with padding": .invalidCard("request_id"),
            "empty title": .invalidCard("title"),
            "blank title": .invalidCard("title"),
            "approval with only approve": .invalidCard("approval_actions"),
            "approval with deny first": .invalidCard("approval_actions"),
            "approval with blank label": .invalidCard("approval_actions"),
            "approval with auth none": .invalidCard("approval_auth"),
            "critical approval without biometric": .invalidCard("critical_auth"),
            "notice with actions": .invalidCard("notice_actions"),
            "notice with auth": .invalidCard("notice_auth"),
            "expires_at equals created_at": .invalidCard("expiry"),
            "2049 bytes": .invalidCard("size"),
        ]
        var sizes: [Int] = []
        for c in cases {
            let name = try #require(c["name"] as? String)
            let bytes = Data(try #require(c["card"] as? String).utf8)
            if c["valid"] as? Bool == true {
                _ = try Card.parse(bytes)
                if name.hasPrefix("exactly 2048") { sizes.append(bytes.count) }
            } else {
                let want = try #require(expected[name], "unlisted vector case: \(name)")
                if name == "2049 bytes" { sizes.append(bytes.count) }
                #expect(throws: want, Comment(rawValue: name)) { try Card.parse(bytes) }
            }
        }
        #expect(sizes == [2048, 2049])
    }

    @Test func parses_the_unlock_card_fields() throws {
        let v = try json("card-signature.json")
        let card = try Card.parse(Data(try #require(v["card"] as? String).utf8))
        #expect(card.kind == .approval && card.auth == .unlock && card.severity == .warning)
        #expect(card.title == "Deploy café-api to production")
        #expect(card.body == "All the tests have run.")
        #expect(card.fields == [CardField(k: "Agent", v: "Claude"), CardField(k: "In", v: "~/code/web/cafe-api")])
        #expect(card.actions.map(\.id) == ["approve", "deny"])
        #expect(card.source == "studio mac")
        #expect(card.createdAt == 1_795_581_172 && card.expiresAt == 1_795_581_472)
    }

    @Test func integer_fields_need_exact_json_types() throws {
        let base = #"{"v":1,"kind":"notice","request_id":"ICEiIyQlJicoKSorLC0uLw","title":"t","severity":"info","actions":[],"auth":"none","created_at":CREATED,"expires_at":EXPIRES}"#
        func card(_ created: String, _ expires: String) -> Data {
            Data(base.replacingOccurrences(of: "CREATED", with: created)
                .replacingOccurrences(of: "EXPIRES", with: expires).utf8)
        }
        _ = try Card.parse(card("1", "18446744073709551615"))
        for bad in ["1.5", "true", "\"1\"", "-1", "1.0", "18446744073709551616", "1e3", "null"] {
            #expect(throws: RipcordError.invalidCard("json"), Comment(rawValue: bad)) { try Card.parse(card(bad, "2000000000")) }
            #expect(throws: RipcordError.invalidCard("json"), Comment(rawValue: bad)) { try Card.parse(card("1", bad)) }
        }
        let v = Data(base.replacingOccurrences(of: "\"v\":1", with: "\"v\":true")
            .replacingOccurrences(of: "CREATED", with: "1").replacingOccurrences(of: "EXPIRES", with: "2").utf8)
        #expect(throws: RipcordError.invalidCard("json")) { try Card.parse(v) }
        let v15 = Data(base.replacingOccurrences(of: "\"v\":1", with: "\"v\":1.5")
            .replacingOccurrences(of: "CREATED", with: "1").replacingOccurrences(of: "EXPIRES", with: "2").utf8)
        #expect(throws: RipcordError.invalidCard("json")) { try Card.parse(v15) }
    }

    @Test func card_signature_vectors() throws {
        let v = try json("card-signature.json")
        func s(_ key: String, in d: [String: Any]) throws -> String { try #require(d[key] as? String) }
        let card = Data(try s("card", in: v).utf8)
        let inbox = try s("inbox_id", in: v), sender = try s("sender_id", in: v)
        let message = cardSigningMessage(inboxID: inbox, senderID: sender, cardBytes: card)
        #expect(message == hexData(try s("signing_message", in: v)))
        #expect(sha256(card) == hexData(try s("card_sha256", in: v)))
        let pub = try SigningPublicKey(sec1: hexData(try s("sender_sig_pub", in: v)))
        #expect(pub.isValid(try Signature(raw: hexData(try s("signature", in: v))), for: message))
        let also = try #require(v["also_valid_signatures"] as? [[String: Any]])
        #expect(!also.isEmpty)
        for a in also {
            #expect(pub.isValid(try Signature(raw: hexData(try s("signature", in: a))), for: message))
        }
        let invalid = try #require(v["invalid"] as? [[String: Any]])
        var seen = Set<String>()
        for c in invalid {
            let name = try s("name", in: c)
            seen.insert(name)
            let key = try SigningPublicKey(sec1: hexData(try s("sender_sig_pub", in: c)))
            let sig = hexData(try s("signature", in: c))
            let msgBytes = cardSigningMessage(
                inboxID: try s("inbox_id", in: c), senderID: try s("sender_id", in: c),
                cardBytes: Data(try s("card", in: c).utf8))
            switch name {
            case "sender ID relabelled", "inbox ID relabelled",
                "card re-written with a space after each key colon", "signed by another key":
                #expect(try s("reason", in: c) == "signature")
                #expect(!key.isValid(try Signature(raw: sig), for: msgBytes), Comment(rawValue: name))
            case "signature cut to 63 bytes":
                #expect(try s("reason", in: c) == "malformed")
                #expect(throws: RipcordError.malformed("signature")) { try Signature(raw: sig) }
            default:
                Issue.record("unlisted vector case: \(name)")
            }
        }
        #expect(seen.count == 5)
    }
}
