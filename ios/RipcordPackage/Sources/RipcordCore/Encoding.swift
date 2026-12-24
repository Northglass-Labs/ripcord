import CryptoKit
import Foundation

/// Domain-separation labels of the protocol (SPEC section 3.4).
public enum DomainTag {
    /// Pairing transcript label.
    public static let pair = "ripcord-pair-v1"
    /// Pairing code label.
    public static let pairCode = "ripcord-pair-code-v1"
    /// Card info and signature label.
    public static let card = "ripcord-card-v1"
    /// Decision signature label.
    public static let decision = "ripcord-decision-v1"
}

/// One field of a `msg()` (SPEC section 2.1).
public enum MsgField: Sendable {
    /// Raw bytes, unchanged.
    case bytes(Data)
    /// Text, as its UTF-8 bytes, never normalized.
    case string(String)
    /// An integer, as 8 big-endian bytes.
    case u64(UInt64)
}

/// Encodes fields as a 4-byte big-endian length followed by the bytes, in order.
public func msg(_ fields: [MsgField]) -> Data {
    var out = Data()
    func push(_ bytes: Data) {
        // Fields come from this process; one over 4 GiB is a programming error.
        var length = UInt32(exactly: bytes.count)!.bigEndian
        withUnsafeBytes(of: &length) { out.append(contentsOf: $0) }
        out.append(bytes)
    }
    for field in fields {
        switch field {
        case .bytes(let data): push(data)
        case .string(let text): push(Data(text.utf8))
        case .u64(let number):
            var big = number.bigEndian
            push(withUnsafeBytes(of: &big) { Data($0) })
        }
    }
    return out
}

/// Inverse of `msg(_:)`. Checks bounds before slicing (SPEC section 2.2): a partial
/// length prefix or a field that overruns the input throws `.malformed("msg")`.
public func splitMsg(_ data: Data) throws -> [Data] {
    let bytes = [UInt8](data)
    var fields: [Data] = []
    var offset = 0
    while offset < bytes.count {
        guard bytes.count - offset >= 4 else { throw RipcordError.malformed("msg") }
        let length = bytes[offset..<offset + 4].reduce(0) { ($0 << 8) | Int($1) }
        offset += 4
        guard length <= bytes.count - offset else { throw RipcordError.malformed("msg") }
        fields.append(Data(bytes[offset..<offset + length]))
        offset += length
    }
    return fields
}

/// Base64url without padding (RFC 4648 section 5), strict on input (SPEC section 2.3).
public enum Base64URL {
    private static let alphabet = Array("ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-_".utf8)

    /// Encodes bytes without padding.
    public static func encode(_ data: Data) -> String {
        var out: [UInt8] = []
        out.reserveCapacity((data.count * 4 + 2) / 3)
        var accumulator: UInt32 = 0
        var bits = 0
        for byte in data {
            accumulator = (accumulator << 8) | UInt32(byte)
            bits += 8
            while bits >= 6 {
                bits -= 6
                out.append(alphabet[Int((accumulator >> UInt32(bits)) & 0x3f)])
            }
            accumulator &= (1 << UInt32(bits)) - 1
        }
        if bits > 0 {
            out.append(alphabet[Int((accumulator << UInt32(6 - bits)) & 0x3f)])
        }
        return String(decoding: out, as: UTF8.self)
    }

    /// Decodes strictly: no `=`, `+`, `/` or whitespace, no length of 1 mod 4,
    /// and zero unused trailing bits. Anything else throws `.malformed("base64url")`.
    public static func decode(_ text: String) throws -> Data {
        let fail = RipcordError.malformed("base64url")
        let chars = Array(text.utf8)
        guard chars.count % 4 != 1 else { throw fail }
        var out = Data()
        var accumulator: UInt32 = 0
        var bits = 0
        for char in chars {
            let value: UInt32
            switch char {
            case UInt8(ascii: "A")...UInt8(ascii: "Z"): value = UInt32(char - UInt8(ascii: "A"))
            case UInt8(ascii: "a")...UInt8(ascii: "z"): value = UInt32(char - UInt8(ascii: "a")) + 26
            case UInt8(ascii: "0")...UInt8(ascii: "9"): value = UInt32(char - UInt8(ascii: "0")) + 52
            case UInt8(ascii: "-"): value = 62
            case UInt8(ascii: "_"): value = 63
            default: throw fail
            }
            accumulator = (accumulator << 6) | value
            bits += 6
            if bits >= 8 {
                bits -= 8
                out.append(UInt8((accumulator >> UInt32(bits)) & 0xff))
                accumulator &= (1 << UInt32(bits)) - 1
            }
        }
        guard accumulator == 0 else { throw fail }
        return out
    }
}

/// An ID is 1 to 64 characters from `[A-Za-z0-9_-]` (SPEC section 2.3).
public func isValidID(_ id: String) -> Bool {
    let bytes = id.utf8
    return (1...64).contains(bytes.count) && bytes.allSatisfy {
        ($0 >= UInt8(ascii: "A") && $0 <= UInt8(ascii: "Z"))
            || ($0 >= UInt8(ascii: "a") && $0 <= UInt8(ascii: "z"))
            || ($0 >= UInt8(ascii: "0") && $0 <= UInt8(ascii: "9"))
            || $0 == UInt8(ascii: "-") || $0 == UInt8(ascii: "_")
    }
}

/// A token is 43 characters of strict base64url that decode to 32 bytes.
public func isToken(_ text: String) -> Bool {
    text.utf8.count == 43 && ((try? Base64URL.decode(text))?.count == 32)
}

/// SHA-256 (FIPS 180-4), 32 bytes.
public func sha256(_ data: Data) -> Data {
    Data(SHA256.hash(data: data))
}
