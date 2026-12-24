import Foundation
import RipcordCore
import Security
import os

/// A place for secrets: the relay device secret, hub device tokens and key handles. Names never contain a
/// token or a URL; use `relay.secret`, `relay.apns`, `hub.<sha256 hex of the hub URL>.token` and `hub.<...>.keys` (see `SecretName`).
public protocol SecretStore: Sendable {
    /// The value, or nil when there is none.
    func read(_ name: String) throws -> Data?
    /// Stores `value`, replacing any earlier one.
    func write(_ name: String, _ value: Data) throws
    /// Removes the value; removing a missing one is not an error.
    func delete(_ name: String) throws
}

/// The names of the secrets, in one place so the app, the extension and the tests cannot drift apart.
/// Names carry a hash of the hub URL, never a token or the URL itself.
public enum SecretName {
    /// The relay `device_secret`.
    public static let relaySecret = "relay.secret"
    /// The APNs token and environment last registered with the relay, as `<env>:<token>`; it tells pairing
    /// whether the relay needs R3.
    public static let relayApns = "relay.apns"

    private static func hubKey(_ hub: String) -> String {
        sha256(Data(hub.utf8)).map { String(format: "%02x", $0) }.joined()
    }

    /// The device token for the inbox on `hub`: `hub.<sha256 hex of the hub URL>.token`.
    public static func hubToken(_ hub: String) -> String { "hub.\(hubKey(hub)).token" }

    /// The key handles for `hub`: `hub.<sha256 hex of the hub URL>.keys`.
    public static func hubKeys(_ hub: String) -> String { "hub.\(hubKey(hub)).keys" }
}

/// Secrets in the data-protection keychain, readable after first unlock on this device only, in an optional
/// shared access group (the app and its notification extension).
public final class KeychainSecretStore: SecretStore {
    private let accessGroup: String?

    /// `accessGroup` is the shared keychain access group, or nil for the app's own.
    public init(accessGroup: String?) { self.accessGroup = accessGroup }

    private func query(_ name: String) throws -> [String: Any] {
        guard !name.isEmpty else { throw StorageError.invalidName }
        var query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: "com.northglass.ripcord",
            kSecAttrAccount as String: name,
            kSecUseDataProtectionKeychain as String: true,
        ]
        if let accessGroup { query[kSecAttrAccessGroup as String] = accessGroup }
        return query
    }

    /// The value, or nil when there is none.
    public func read(_ name: String) throws -> Data? {
        var query = try query(name)
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess, let data = result as? Data else { throw StorageError.keychain(status) }
        return data
    }

    /// Stores `value`, replacing an existing item.
    public func write(_ name: String, _ value: Data) throws {
        let base = try query(name)
        let update = SecItemUpdate(
            base as CFDictionary,
            [kSecValueData as String: value, kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly]
                as CFDictionary)
        if update == errSecSuccess { return }
        guard update == errSecItemNotFound else { throw StorageError.keychain(update) }
        var add = base
        add[kSecValueData as String] = value
        add[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        let status = SecItemAdd(add as CFDictionary, nil)
        guard status == errSecSuccess else { throw StorageError.keychain(status) }
    }

    /// Removes the item; a missing one is not an error.
    public func delete(_ name: String) throws {
        let status = SecItemDelete(try query(name) as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else { throw StorageError.keychain(status) }
    }
}

/// Secrets in memory: tests and previews.
public final class MemorySecretStore: SecretStore {
    private let values = OSAllocatedUnfairLock<[String: Data]>(initialState: [:])

    /// An empty store.
    public init() {}

    /// The value, or nil when there is none.
    public func read(_ name: String) throws -> Data? { values.withLock { $0[name] } }

    /// Stores `value`, replacing any earlier one.
    public func write(_ name: String, _ value: Data) throws { values.withLock { $0[name] = value } }

    /// Removes the value; a missing one is not an error.
    public func delete(_ name: String) throws { values.withLock { $0[name] = nil } }
}
