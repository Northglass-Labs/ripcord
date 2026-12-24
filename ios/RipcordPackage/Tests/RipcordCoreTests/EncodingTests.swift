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

private func hexString(_ data: Data) -> String {
    data.map { String(format: "%02x", $0) }.joined()
}

@Suite struct EncodingTests {
    @Test func msg_vectors() throws {
        let root = try #require(JSONSerialization.jsonObject(with: vectorFile("msg.json")) as? [String: Any])
        let cases = try #require(root["cases"] as? [[String: Any]])
        #expect(!cases.isEmpty)
        for entry in cases {
            let name = entry["name"] as? String ?? "?"
            let rawFields = try #require(entry["fields"] as? [[String: Any]])
            var fields: [MsgField] = []
            var expectedParts: [Data] = []
            for raw in rawFields {
                if let text = raw["str"] as? String {
                    fields.append(.string(text))
                    expectedParts.append(Data(text.utf8))
                } else if let h = raw["hex"] as? String {
                    fields.append(.bytes(hex(h)))
                    expectedParts.append(hex(h))
                } else if let n = raw["u64"] as? NSNumber {
                    fields.append(.u64(n.uint64Value))
                    var be = n.uint64Value.bigEndian
                    expectedParts.append(Data(bytes: &be, count: 8))
                } else {
                    Issue.record("unknown field in case \(name)")
                }
            }
            let expected = hex(try #require(entry["expected"] as? String))
            let encoded = msg(fields)
            #expect(hexString(encoded) == hexString(expected), "case \(name)")
            #expect(try splitMsg(encoded) == expectedParts, "case \(name)")
        }
    }

    @Test func split_msg_checks_bounds() {
        for bytes in [Data([0, 0, 0]), Data([0xff, 0xff, 0xff, 0xff]), Data([0, 0, 0, 2, 0x61])] {
            #expect(throws: RipcordError.malformed("msg")) { try splitMsg(bytes) }
        }
    }

    @Test func strict_base64url() throws {
        let bytes = Data(0..<32)
        let text = Base64URL.encode(bytes)
        #expect(text == "AAECAwQFBgcICQoLDA0ODxAREhMUFRYXGBkaGxwdHh8")
        #expect(try Base64URL.decode(text) == bytes)
        #expect(try Base64URL.decode("") == Data())
        for bad in ["AA==", "A+8", "A/8", "AA A", "A", "AB", "AAB", "AA\n", "é"] {
            #expect(throws: RipcordError.malformed("base64url"), "\(bad)") { try Base64URL.decode(bad) }
        }
    }

    @Test func ids_and_tokens() {
        #expect(isValidID("inbox-1"))
        #expect(isValidID(String(repeating: "a", count: 64)))
        #expect(!isValidID(""))
        #expect(!isValidID(String(repeating: "a", count: 65)))
        #expect(!isValidID("a.b"))
        #expect(!isValidID("a/b"))
        let token = Base64URL.encode(Data(repeating: 7, count: 32))
        #expect(token.count == 43)
        #expect(isToken(token))
        #expect(!isToken(String(token.dropLast())))
        #expect(!isToken(token + "A"))
        #expect(!isToken(String(repeating: "A", count: 42) + "B"))  // non-zero trailing bits
    }

    @Test func sha256_known_answer() {
        #expect(hexString(sha256(Data("abc".utf8))) == "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad")
    }
}
