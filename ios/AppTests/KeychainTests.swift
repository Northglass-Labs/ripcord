import Foundation
import RipcordKit
import Testing

@testable import Ripcord

/// Checks that need the app's real entitlements, so they run hosted in the app on the simulator: the shared
/// keychain access group and the app group container.
@Suite struct KeychainTests {
    private func store() throws -> KeychainSecretStore {
        KeychainSecretStore(accessGroup: try RipcordEnvironment.keychainGroup(bundle: .main))
    }

    @Test func keychain_store_shares_the_access_group() throws {
        let store = try store()
        let name = "test.\(UUID().uuidString)"
        defer { try? store.delete(name) }
        let value = Data("value".utf8)
        try store.write(name, value)
        #expect(try store.read(name) == value)
        try store.delete(name)
        #expect(try store.read(name) == nil)
    }

    @Test func app_group_container_is_available() throws {
        let root = try RipcordEnvironment.appGroupContainer()
        #expect(FileManager.default.fileExists(atPath: root.path))
        let file = root.appendingPathComponent("protection-\(UUID().uuidString).txt")
        defer { try? FileManager.default.removeItem(at: file) }
        try Data("x".utf8).write(to: file, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
        let attributes = try FileManager.default.attributesOfItem(atPath: file.path)
        // The simulator's file system reports no protection class (nil); a device reports the one requested, and
        // a run on an iPhone checks it there. Where a class is reported it must be the requested one.
        let value = attributes[.protectionKey] as? FileProtectionType
        if let value { #expect(value == .completeUntilFirstUserAuthentication) }
    }

    @Test func a_write_replaces_an_existing_item() throws {
        let store = try store()
        let name = "test.\(UUID().uuidString)"
        defer { try? store.delete(name) }
        try store.write(name, Data("one".utf8))
        try store.write(name, Data("two".utf8))
        #expect(try store.read(name) == Data("two".utf8))
    }

    @Test func reading_a_missing_name_returns_nil() throws {
        #expect(try store().read("missing.\(UUID().uuidString)") == nil)
    }

    @Test func deleting_a_missing_name_does_not_throw() throws {
        try store().delete("missing.\(UUID().uuidString)")
    }

    @Test func the_access_group_comes_from_the_bundle() throws {
        let group = try RipcordEnvironment.keychainGroup(bundle: .main)
        #expect(group.hasSuffix("com.northglass.ripcord.shared"))
        #expect(!group.contains("$("))
    }
}
