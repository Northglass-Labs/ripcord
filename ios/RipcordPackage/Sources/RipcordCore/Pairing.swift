import CryptoKit
import Foundation

private func isLowerAlnum(_ byte: UInt8) -> Bool {
    (byte >= UInt8(ascii: "a") && byte <= UInt8(ascii: "z")) || (byte >= UInt8(ascii: "0") && byte <= UInt8(ascii: "9"))
}

/// True for a canonical hub URL (SPEC section 4.2): `https://<host>[:<port>]`, or `http://localhost[:<port>]`
/// or `http://127.0.0.1[:<port>]`. The host is dot-separated labels of 1 to 63 characters from `[a-z0-9-]`,
/// each starting and ending with a letter or digit; the port is 1 to 65535 with no leading zero.
public func isCanonicalHubURL(_ url: String) -> Bool {
    let bytes = Array(url.utf8)
    let isHTTPS = bytes.starts(with: "https://".utf8)
    guard isHTTPS || bytes.starts(with: "http://".utf8) else { return false }
    let rest = Array(bytes.dropFirst(isHTTPS ? 8 : 7))
    var host = rest[...]
    if let colon = rest.firstIndex(of: UInt8(ascii: ":")) {
        host = rest[..<colon]
        let port = rest[(colon + 1)...]
        guard (1...5).contains(port.count), port.first != UInt8(ascii: "0"),
            port.allSatisfy({ $0 >= UInt8(ascii: "0") && $0 <= UInt8(ascii: "9") }),
            let value = Int(String(decoding: port, as: UTF8.self)), value <= 65535
        else { return false }
    }
    if !isHTTPS {
        guard host.elementsEqual("localhost".utf8) || host.elementsEqual("127.0.0.1".utf8) else { return false }
    }
    for label in host.split(separator: UInt8(ascii: "."), omittingEmptySubsequences: false) {
        guard (1...63).contains(label.count),
            let first = label.first, let last = label.last, isLowerAlnum(first), isLowerAlnum(last),
            label.allSatisfy({ isLowerAlnum($0) || $0 == UInt8(ascii: "-") })
        else { return false }
    }
    return !host.isEmpty
}

/// A parsed, validated pairing invite (SPEC section 4.2).
public struct Invite: Sendable {
    /// The canonical hub URL, exactly as written (the transcript uses it verbatim).
    public let hub: String
    /// The pairing ID.
    public let pairingID: String
    /// The 32-byte pairing secret.
    public let secret: Data
    /// The sender's signing public key.
    public let sender: SigningPublicKey

    /// Runs the nine checks of SPEC section 4.2 in order and stops at the first failure:
    /// `.malformed("uri")`, `.unsupportedVersion`, `.malformed("hub")`, `.malformed("p")`,
    /// `.malformed("s")`, `.malformed("spk")` or `.invalidKey`.
    public static func parse(_ uri: String) throws -> Invite {
        // Work on unicode scalars, never Characters: a combining mark must not hide a
        // forbidden character or a separator inside one grapheme.
        let prefix = "ripcord://pair?".unicodeScalars
        let scalars = uri.unicodeScalars
        let bad = RipcordError.malformed("uri")
        guard scalars.starts(with: prefix) else { throw bad }
        let forbidden: Set<Unicode.Scalar> = ["#", "%", "+"]
        guard !scalars.contains(where: { forbidden.contains($0) || $0.properties.isWhitespace }) else { throw bad }

        var values: [String: String] = [:]
        for pair in scalars.dropFirst(prefix.count).split(separator: "&", omittingEmptySubsequences: false) {
            guard let equals = pair.firstIndex(of: "=") else { throw bad }
            let key = String(String.UnicodeScalarView(pair[..<equals]))
            let value = String(String.UnicodeScalarView(pair[pair.index(after: equals)...]))
            guard !key.isEmpty, !value.isEmpty, values[key] == nil else { throw bad }
            values[key] = value
        }
        guard let version = values["v"] else { throw bad }
        guard version == "1" else { throw RipcordError.unsupportedVersion }
        guard Set(values.keys) == ["v", "hub", "p", "s", "spk"] else { throw bad }

        let hub = values["hub"]!
        guard isCanonicalHubURL(hub) else { throw RipcordError.malformed("hub") }
        let pairingID = values["p"]!
        guard isValidID(pairingID) else { throw RipcordError.malformed("p") }
        guard let secret = try? Base64URL.decode(values["s"]!), secret.count == 32 else {
            throw RipcordError.malformed("s")
        }
        guard let spk = try? Base64URL.decode(values["spk"]!) else { throw RipcordError.malformed("spk") }
        return Invite(hub: hub, pairingID: pairingID, secret: secret, sender: try SigningPublicKey(sec1: spk))
    }
}

/// The pairing transcript (SPEC section 4.3).
public func transcript(pairingID: String, hub: String, sender: SigningPublicKey, device: DevicePublicKeys) -> Data {
    msg([
        .string(DomainTag.pair), .string(pairingID), .string(hub), .bytes(sender.sec1),
        .bytes(device.sig.sec1), .bytes(device.sigStrict.sec1), .bytes(device.kem.sec1),
    ])
}

/// `HMAC-SHA256(secret, transcript)`, sent by the phone (SPEC section 4.4).
public func pairingMAC(secret: Data, transcript: Data) -> Data {
    Data(HMAC<SHA256>.authenticationCode(for: transcript, using: SymmetricKey(data: secret)))
}

/// Checks the sender's `HMAC-SHA256(secret, "confirm" || transcript)` in constant time.
/// A MAC of the wrong length or value throws `.badMAC`.
public func verifyConfirmMAC(secret: Data, transcript: Data, mac: Data) throws {
    let message = Data("confirm".utf8) + transcript
    guard mac.count == 32,
        HMAC<SHA256>.isValidAuthenticationCode(mac, authenticating: message, using: SymmetricKey(data: secret))
    else { throw RipcordError.badMAC }
}

/// The six-digit pairing code (SPEC section 4.5), with leading zeros and no space.
public func pairingCode(transcript: Data) -> String {
    let digest = sha256(msg([.string(DomainTag.pairCode), .bytes(transcript)]))
    let value = digest.prefix(4).reduce(UInt32(0)) { ($0 << 8) | UInt32($1) } % 1_000_000
    return String(format: "%06u", value)
}
