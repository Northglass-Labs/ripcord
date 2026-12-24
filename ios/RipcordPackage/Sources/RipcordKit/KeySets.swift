import CryptoKit
import Foundation
import LocalAuthentication
import RipcordCore
import Security

/// Why a key, secret or file operation failed. Cases carry no secrets.
public enum StorageError: Error, Equatable, Sendable {
    /// The Secure Enclave is not available or refused to make a key. A device build never falls back to software keys.
    case secureEnclaveUnavailable
    /// Neither Face ID nor Touch ID is set up, and `dk_sig_strict` is bound to an enrolled face or finger.
    case biometryNotSetUp
    /// The keychain returned this `OSStatus`.
    case keychain(Int32)
    /// A secret name that is empty.
    case invalidName
}

/// The three private keys a phone holds for one hub.
public struct KeySet: Sendable {
    /// `dk_sig`: signs answers to `unlock` cards.
    public let sig: MessageSigner
    /// `dk_sig_strict`: signs answers to `biometric` cards.
    public let sigStrict: MessageSigner
    /// `dk_kem`: opens HPKE envelopes.
    public let kem: CardDecryptor

    /// Bundles the three keys.
    public init(sig: MessageSigner, sigStrict: MessageSigner, kem: CardDecryptor) {
        self.sig = sig
        self.sigStrict = sigStrict
        self.kem = kem
    }

    /// The public halves, as sent to the hub when pairing.
    public var publicKeys: DevicePublicKeys {
        DevicePublicKeys(sig: sig.publicKey, sigStrict: sigStrict.publicKey, kem: kem.publicKey)
    }
}

/// Makes a hub's key set and restores it from the handles kept in the secret store.
public protocol KeyFactory: Sendable {
    /// Makes a fresh key set and the handles that restore it. Keep the handles in the keychain, never in a log.
    func create() throws -> (KeySet, handles: Data)
    /// Restores a key set from handles this factory made; anything else throws.
    func restore(handles: Data) throws -> KeySet
    /// Restores only the key that opens cards (`dk_kem`), from the same handles. The notification extension and
    /// the ingest path need nothing else, and the two signing keys are usable only while the phone is unlocked
    /// (one also needs Face ID), so they are never loaded where only decryption is wanted.
    func restoreDecryptor(handles: Data) throws -> CardDecryptor
}

private let handlesVersion = "ripcord-keys-v1"

private func frameHandles(kind: String, sig: Data, sigStrict: Data, kem: Data) -> Data {
    msg([.string(handlesVersion), .string(kind), .bytes(sig), .bytes(sigStrict), .bytes(kem)])
}

/// Splits handles of the given kind into `(sig, sigStrict, kem)`; a wrong version or kind throws
/// `.invalidKey`, a wrong field count or bad framing `.malformed("msg")`.
private func splitHandles(_ handles: Data, kind: String) throws -> (Data, Data, Data) {
    let fields = try splitMsg(handles)
    guard fields.count == 5 else { throw RipcordError.malformed("msg") }
    guard fields[0] == Data(handlesVersion.utf8), fields[1] == Data(kind.utf8) else { throw RipcordError.invalidKey }
    return (fields[2], fields[3], fields[4])
}

/// Software P-256 keys: the simulator, macOS and tests. Never used on a device.
public struct SoftwareKeyFactory: KeyFactory {
    /// Makes a factory.
    public init() {}

    /// Makes three fresh software keys; the handles are their raw private scalars.
    public func create() throws -> (KeySet, handles: Data) {
        let sig = SoftwareSigner(), strict = SoftwareSigner(), kem = SoftwareDecryptor()
        let handles = frameHandles(kind: "software", sig: sig.raw, sigStrict: strict.raw, kem: kem.raw)
        return (KeySet(sig: sig, sigStrict: strict, kem: kem), handles)
    }

    /// Restores software keys from handles made by `create()`.
    public func restore(handles: Data) throws -> KeySet {
        let (sig, strict, kem) = try splitHandles(handles, kind: "software")
        return KeySet(
            sig: try SoftwareSigner(raw: sig), sigStrict: try SoftwareSigner(raw: strict),
            kem: try SoftwareDecryptor(raw: kem))
    }

    /// Restores only `dk_kem` from handles made by `create()`.
    public func restoreDecryptor(handles: Data) throws -> CardDecryptor {
        try SoftwareDecryptor(raw: try splitHandles(handles, kind: "software").2)
    }
}

/// Secure Enclave keys: device builds. If the Secure Enclave refuses, it throws; there is no software fallback.
public struct EnclaveKeyFactory: KeyFactory {
    /// Makes a factory.
    public init() {}

    /// Whether a face or a finger is enrolled, so that `dk_sig_strict` can be made. True as well while biometry is locked
    /// out or not allowed for the app: then something is enrolled, or `create()` fails by itself.
    static func biometryIsSetUp(_ context: LAContext = LAContext()) -> Bool {
        var error: NSError?
        if context.canEvaluatePolicy(.deviceOwnerAuthenticationWithBiometrics, error: &error) { return true }
        return error?.code != LAError.biometryNotEnrolled.rawValue && error?.code != LAError.passcodeNotSet.rawValue
    }

    private func access(_ accessible: CFString, _ flags: SecAccessControlCreateFlags) throws -> SecAccessControl {
        var error: Unmanaged<CFError>?
        guard let control = SecAccessControlCreateWithFlags(nil, accessible, flags, &error) else {
            throw StorageError.secureEnclaveUnavailable
        }
        return control
    }

    /// Makes the three keys inside the Secure Enclave: `dk_kem` after first unlock; `dk_sig` when unlocked;
    /// `dk_sig_strict` when unlocked and bound to the current biometric enrolment. The handles are their
    /// `dataRepresentation`s.
    public func create() throws -> (KeySet, handles: Data) {
        guard SecureEnclave.isAvailable else { throw StorageError.secureEnclaveUnavailable }
        guard Self.biometryIsSetUp() else { throw StorageError.biometryNotSetUp }
        let kemAccess = try access(kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly, .privateKeyUsage)
        let sigAccess = try access(kSecAttrAccessibleWhenUnlockedThisDeviceOnly, .privateKeyUsage)
        let strictAccess = try access(
            kSecAttrAccessibleWhenUnlockedThisDeviceOnly, [.privateKeyUsage, .biometryCurrentSet])
        do {
            let kem = try SecureEnclave.P256.KeyAgreement.PrivateKey(accessControl: kemAccess)
            let sig = try SecureEnclave.P256.Signing.PrivateKey(accessControl: sigAccess)
            let strict = try SecureEnclave.P256.Signing.PrivateKey(accessControl: strictAccess)
            let handles = frameHandles(
                kind: "enclave", sig: sig.dataRepresentation, sigStrict: strict.dataRepresentation,
                kem: kem.dataRepresentation)
            return (try restore(handles: handles), handles)
        } catch {
            throw StorageError.secureEnclaveUnavailable
        }
    }

    /// Restores Secure Enclave keys from handles made by `create()`.
    public func restore(handles: Data) throws -> KeySet {
        let (sig, strict, kem) = try splitHandles(handles, kind: "enclave")
        return KeySet(
            sig: try EnclaveSigner(dataRepresentation: sig), sigStrict: try EnclaveSigner(dataRepresentation: strict),
            kem: try EnclaveDecryptor(dataRepresentation: kem))
    }

    /// Restores only `dk_kem` (after first unlock) from handles made by `create()`; the signing keys stay unloaded.
    public func restoreDecryptor(handles: Data) throws -> CardDecryptor {
        try EnclaveDecryptor(dataRepresentation: try splitHandles(handles, kind: "enclave").2)
    }
}

/// The key factory for this build: Secure Enclave keys on an iPhone, software keys on the simulator and macOS.
/// Nothing else decides.
public func keyFactoryForThisBuild() -> KeyFactory {
    #if os(iOS) && !targetEnvironment(simulator)
        return EnclaveKeyFactory()
    #else
        return SoftwareKeyFactory()
    #endif
}
