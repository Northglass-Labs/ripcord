import CryptoKit
import Foundation

/// The HPKE suite of the protocol (SPEC section 3.4): DHKEM(P-256, HKDF-SHA256),
/// HKDF-SHA256, AES-256-GCM, base mode.
private let hpkeSuite = HPKE.Ciphersuite.P256_SHA256_AES_GCM_256

/// The order `n` of the P-256 group, big-endian.
private let curveOrder: [UInt8] = [
    0xff, 0xff, 0xff, 0xff, 0x00, 0x00, 0x00, 0x00, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff,
    0xbc, 0xe6, 0xfa, 0xad, 0xa7, 0x17, 0x9e, 0x84, 0xf3, 0xb9, 0xca, 0xc2, 0xfc, 0x63, 0x25, 0x51,
]

/// A 65-byte SEC1 uncompressed point starting `04`, or `.invalidKey` (SPEC section 3.2).
private func checkedSEC1(_ bytes: Data) throws -> Data {
    guard bytes.count == 65, bytes.first == 0x04 else { throw RipcordError.invalidKey }
    return Data(bytes)
}

/// True when `value` (32 bytes, big-endian) is in `[1, n-1]`.
private func isScalarInRange(_ value: Data) -> Bool {
    let bytes = [UInt8](value)
    guard bytes.count == 32, bytes.contains(where: { $0 != 0 }) else { return false }
    for (a, b) in zip(bytes, curveOrder) where a != b { return a < b }
    return false  // equal to n
}

/// A P-256 public key that verifies signatures (SPEC section 3.2).
public struct SigningPublicKey: Equatable, Sendable {
    private let key: P256.Signing.PublicKey

    /// Parses a 65-byte SEC1 uncompressed point on the curve; anything else throws `.invalidKey`.
    public init(sec1: Data) throws {
        let bytes = try checkedSEC1(sec1)
        guard let key = try? P256.Signing.PublicKey(x963Representation: bytes) else { throw RipcordError.invalidKey }
        self.key = key
    }

    /// The 65-byte SEC1 uncompressed encoding.
    public var sec1: Data { key.x963Representation }

    /// True when `signature` is a valid ECDSA P-256 / SHA-256 signature over `message`.
    /// High and low S both verify (SPEC section 3.3).
    public func isValid(_ signature: Signature, for message: Data) -> Bool {
        guard let parsed = try? P256.Signing.ECDSASignature(rawRepresentation: signature.raw) else { return false }
        return key.isValidSignature(parsed, for: message)
    }

    /// Two keys are equal when their SEC1 encodings are.
    public static func == (lhs: SigningPublicKey, rhs: SigningPublicKey) -> Bool { lhs.sec1 == rhs.sec1 }
}

/// A P-256 public key that receives HPKE envelopes (SPEC section 3.2).
public struct KemPublicKey: Equatable, Sendable {
    private let key: P256.KeyAgreement.PublicKey

    /// Parses a 65-byte SEC1 uncompressed point on the curve; anything else throws `.invalidKey`.
    public init(sec1: Data) throws {
        let bytes = try checkedSEC1(sec1)
        guard let key = try? P256.KeyAgreement.PublicKey(x963Representation: bytes) else { throw RipcordError.invalidKey }
        self.key = key
    }

    /// The 65-byte SEC1 uncompressed encoding.
    public var sec1: Data { key.x963Representation }

    /// Two keys are equal when their SEC1 encodings are.
    public static func == (lhs: KemPublicKey, rhs: KemPublicKey) -> Bool { lhs.sec1 == rhs.sec1 }
}

/// A 64-byte ECDSA signature, `r || s`, each in `[1, n-1]` (SPEC section 3.2).
public struct Signature: Equatable, Sendable {
    /// The 64 bytes `r || s`.
    public let raw: Data

    /// Accepts exactly 64 bytes with `r` and `s` in `[1, n-1]`; anything else throws `.malformed("signature")`.
    public init(raw: Data) throws {
        guard raw.count == 64, isScalarInRange(raw.prefix(32)), isScalarInRange(raw.suffix(32)) else {
            throw RipcordError.malformed("signature")
        }
        self.raw = Data(raw)
    }
}

/// The three public keys a phone holds for one hub.
public struct DevicePublicKeys: Equatable, Sendable {
    /// `dk_sig`: signs answers to `unlock` cards.
    public var sig: SigningPublicKey
    /// `dk_sig_strict`: signs answers to `biometric` cards.
    public var sigStrict: SigningPublicKey
    /// `dk_kem`: the HPKE recipient key.
    public var kem: KemPublicKey

    /// Bundles the three keys.
    public init(sig: SigningPublicKey, sigStrict: SigningPublicKey, kem: KemPublicKey) {
        self.sig = sig
        self.sigStrict = sigStrict
        self.kem = kem
    }
}

/// Something that signs a message with a P-256 key (ECDSA, SHA-256).
public protocol MessageSigner: Sendable {
    /// The public half.
    var publicKey: SigningPublicKey { get }
    /// Signs `message`; the signer hashes it.
    func sign(_ message: Data) throws -> Signature
}

/// Something that opens HPKE envelopes addressed to its public key.
public protocol CardDecryptor: Sendable {
    /// The public half.
    var publicKey: KemPublicKey { get }
    /// Opens a single-shot HPKE message; any failure throws `.decryptFailed`.
    func open(enc: Data, ct: Data, info: Data, aad: Data) throws -> Data
}

private func openEnvelope<K: HPKEDiffieHellmanPrivateKey>(
    _ key: K, enc: Data, ct: Data, info: Data, aad: Data
) throws -> Data {
    do {
        var recipient = try HPKE.Recipient(privateKey: key, ciphersuite: hpkeSuite, info: info, encapsulatedKey: enc)
        return try recipient.open(ct, authenticating: aad)
    } catch {
        throw RipcordError.decryptFailed
    }
}

/// A signing key held in memory: simulator builds and tests.
public struct SoftwareSigner: MessageSigner {
    private let key: P256.Signing.PrivateKey

    /// Generates a fresh key.
    public init() { key = P256.Signing.PrivateKey() }

    /// Restores a key from its 32-byte private scalar; anything invalid throws `.invalidKey`.
    public init(raw: Data) throws {
        guard let key = try? P256.Signing.PrivateKey(rawRepresentation: raw) else { throw RipcordError.invalidKey }
        self.key = key
    }

    /// The 32-byte private scalar. Keep it in the keychain, never in a log.
    public var raw: Data { key.rawRepresentation }

    /// The matching public key.
    public var publicKey: SigningPublicKey {
        // A CryptoKit public key always re-parses.
        try! SigningPublicKey(sec1: key.publicKey.x963Representation)
    }

    /// Signs `message` (ECDSA P-256 over SHA-256); the key hashes, the caller does not.
    public func sign(_ message: Data) throws -> Signature {
        try Signature(raw: try key.signature(for: message).rawRepresentation)
    }
}

/// An HPKE recipient key held in memory: simulator builds and tests.
public struct SoftwareDecryptor: CardDecryptor {
    private let key: P256.KeyAgreement.PrivateKey

    /// Generates a fresh key.
    public init() { key = P256.KeyAgreement.PrivateKey() }

    /// Restores a key from its 32-byte private scalar; anything invalid throws `.invalidKey`.
    public init(raw: Data) throws {
        guard let key = try? P256.KeyAgreement.PrivateKey(rawRepresentation: raw) else { throw RipcordError.invalidKey }
        self.key = key
    }

    /// The 32-byte private scalar. Keep it in the keychain, never in a log.
    public var raw: Data { key.rawRepresentation }

    /// The matching public key.
    public var publicKey: KemPublicKey {
        try! KemPublicKey(sec1: key.publicKey.x963Representation)
    }

    /// Opens a single-shot HPKE message addressed to this key; any failure throws `.decryptFailed`.
    public func open(enc: Data, ct: Data, info: Data, aad: Data) throws -> Data {
        try openEnvelope(key, enc: enc, ct: ct, info: info, aad: aad)
    }
}

/// A Secure Enclave signing key, restored from its `dataRepresentation` handle. Device builds only
/// in practice: the simulator has no Secure Enclave.
public struct EnclaveSigner: MessageSigner, @unchecked Sendable {
    private let key: SecureEnclave.P256.Signing.PrivateKey

    /// Restores the key from the handle stored in the keychain; a bad handle throws `.invalidKey`.
    public init(dataRepresentation: Data) throws {
        guard let key = try? SecureEnclave.P256.Signing.PrivateKey(dataRepresentation: dataRepresentation) else {
            throw RipcordError.invalidKey
        }
        self.key = key
    }

    /// The matching public key.
    public var publicKey: SigningPublicKey {
        try! SigningPublicKey(sec1: key.publicKey.x963Representation)
    }

    /// Signs `message` (ECDSA P-256 over SHA-256); the key hashes, the caller does not.
    public func sign(_ message: Data) throws -> Signature {
        try Signature(raw: try key.signature(for: message).rawRepresentation)
    }
}

/// A Secure Enclave key-agreement key, restored from its `dataRepresentation` handle. Device builds
/// only in practice: the simulator has no Secure Enclave.
public struct EnclaveDecryptor: CardDecryptor, @unchecked Sendable {
    private let key: SecureEnclave.P256.KeyAgreement.PrivateKey

    /// Restores the key from the handle stored in the keychain; a bad handle throws `.invalidKey`.
    public init(dataRepresentation: Data) throws {
        guard let key = try? SecureEnclave.P256.KeyAgreement.PrivateKey(dataRepresentation: dataRepresentation) else {
            throw RipcordError.invalidKey
        }
        self.key = key
    }

    /// The matching public key.
    public var publicKey: KemPublicKey {
        try! KemPublicKey(sec1: key.publicKey.x963Representation)
    }

    /// Opens a single-shot HPKE message addressed to this key; any failure throws `.decryptFailed`.
    public func open(enc: Data, ct: Data, info: Data, aad: Data) throws -> Data {
        try openEnvelope(key, enc: enc, ct: ct, info: info, aad: aad)
    }
}
