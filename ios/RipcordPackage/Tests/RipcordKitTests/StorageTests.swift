import CryptoKit
import Foundation
import LocalAuthentication
import RipcordCore
import Testing

@testable import RipcordKit

private let hubURL = "https://hub.example.com"
private let t0: UInt64 = 1_795_581_172

/// Answers as iOS does when Face ID and Touch ID can be used (nil), or with the reason why not.
private final class StubContext: LAContext {
    private let reason: LAError.Code?
    init(_ reason: LAError.Code?) {
        self.reason = reason
        super.init()
    }
    override func canEvaluatePolicy(_ policy: LAPolicy, error: NSErrorPointer) -> Bool {
        guard let reason else { return true }
        error?.pointee = NSError(domain: LAErrorDomain, code: reason.rawValue)
        return false
    }
}

private func hexBytes(_ text: String) -> Data {
    var out = Data()
    var index = text.startIndex
    while index < text.endIndex {
        let next = text.index(index, offsetBy: 2)
        out.append(UInt8(text[index..<next], radix: 16)!)
        index = next
    }
    return out
}

private func vectorJSON(_ name: String) throws -> [String: Any] {
    let url = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent()
        .appendingPathComponent("../../../../protocol/vectors/\(name)")
        .standardizedFileURL
    return try #require(JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
}

private func scratchDirectory() throws -> URL {
    let url = FileManager.default.temporaryDirectory.appendingPathComponent("ripcord-test-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    return url
}

private func record(_ request: String, expiresAt: UInt64) -> CardRecord {
    CardRecord(
        hub: hubURL, inboxID: "inbox1", senderID: "sender1", requestID: request, cardBytes: Data([1, 2, 3]),
        state: .pending, pendingAnswer: nil, receivedAt: t0, expiresAt: expiresAt, blockedReason: nil)
}

private func frame(_ fields: [MsgField]) -> Data { msg(fields) }

@Suite struct StorageTests {
    @Test func software_key_sets_round_trip() throws {
        let factory = SoftwareKeyFactory()
        let (created, handles) = try factory.create()
        let restored = try factory.restore(handles: handles)
        #expect(restored.publicKeys == created.publicKeys)
        #expect(created.sig.publicKey != created.sigStrict.publicKey)

        // A key set assembled from the vector's recipient key opens the valid envelope.
        let vector = try vectorJSON("hpke-envelope.json")
        let decryptor = try SoftwareDecryptor(raw: hexBytes(try #require(vector["recipient_kem_sk"] as? String)))
        let set = KeySet(sig: SoftwareSigner(), sigStrict: SoftwareSigner(), kem: decryptor)
        let valid = try #require(vector["valid"] as? [String: Any])
        func field(_ name: String) throws -> Data { hexBytes(try #require(valid[name] as? String)) }
        let plain = try set.kem.open(enc: field("enc"), ct: field("ct"), info: field("info"), aad: field("aad"))
        #expect(plain == (try field("plaintext")))
    }

    @Test func restore_rejects_foreign_handles() throws {
        let factory = SoftwareKeyFactory()
        let (_, handles) = try factory.create()
        let fields = try splitMsg(handles)
        #expect(fields.count == 5)
        func framed(_ fields: [MsgField]) -> Data { frame(fields) }
        let sig = MsgField.bytes(fields[2]), strict = MsgField.bytes(fields[3]), kem = MsgField.bytes(fields[4])

        #expect(throws: RipcordError.invalidKey) {
            try factory.restore(handles: framed([.string("ripcord-keys-v2"), .string("software"), sig, strict, kem]))
        }
        #expect(throws: RipcordError.invalidKey) {
            try factory.restore(handles: framed([.string("ripcord-keys-v1"), .string("enclave"), sig, strict, kem]))
        }
        #expect(throws: RipcordError.invalidKey) {
            try EnclaveKeyFactory().restore(handles: handles)
        }
        #expect(throws: RipcordError.malformed("msg")) {
            try factory.restore(handles: framed([.string("ripcord-keys-v1"), .string("software"), sig, strict]))
        }
        #expect(throws: RipcordError.malformed("msg")) { try factory.restore(handles: Data([0, 0, 0, 9, 1])) }
        #expect(throws: RipcordError.invalidKey) {
            try factory.restore(
                handles: framed([.string("ripcord-keys-v1"), .string("software"), sig, strict, .bytes(Data(count: 32))]))
        }
    }

    @Test func device_builds_never_use_software_keys() {
        #if os(iOS) && !targetEnvironment(simulator)
            #expect(keyFactoryForThisBuild() is EnclaveKeyFactory)
        #else
            #expect(keyFactoryForThisBuild() is SoftwareKeyFactory)
            #expect(!(keyFactoryForThisBuild() is EnclaveKeyFactory))
        #endif
    }

    /// The strict key is bound to the enrolled face or finger. Locked out, or not allowed for Ripcord, is a state that
    /// passes: something is set up, so the key can be made.
    @Test func the_strict_key_needs_an_enrolled_face_or_finger() {
        #expect(EnclaveKeyFactory.biometryIsSetUp(StubContext(nil)))
        #expect(!EnclaveKeyFactory.biometryIsSetUp(StubContext(.biometryNotEnrolled)))
        #expect(!EnclaveKeyFactory.biometryIsSetUp(StubContext(.passcodeNotSet)))
        #expect(EnclaveKeyFactory.biometryIsSetUp(StubContext(.biometryLockout)))
        #expect(EnclaveKeyFactory.biometryIsSetUp(StubContext(.biometryNotAvailable)))
    }

    @Test func state_round_trips_and_refuses_damage() throws {
        let directory = try scratchDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = StateStore(directory: directory)

        let empty = try store.load()
        #expect(empty.deviceName == "iPhone")
        #expect(empty.hubs.isEmpty && empty.senders.isEmpty)

        var state = AppState(deviceName: "Test iPhone", hubs: [], senders: [])
        state.hubs.append(HubRecord(hub: hubURL, inboxID: "inbox1", capID: "cap1"))
        state.senders.append(
            SenderRecord(
                hub: hubURL, inboxID: "inbox1", senderID: "sender1", name: "studio mac",
                spk: Data(repeating: 4, count: 65), pairedAt: t0))
        try store.save(state)
        #expect(try store.load() == state)

        try Data("not json".utf8).write(to: directory.appendingPathComponent("state.json"))
        #expect(throws: (any Error).self) { try store.load() }
        // The damaged file is left alone, not reset.
        #expect(try Data(contentsOf: directory.appendingPathComponent("state.json")) == Data("not json".utf8))
    }

    @Test func cards_are_purged_after_seven_days() throws {
        let directory = try scratchDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let archive = CardArchive(directory: directory)
        try archive.put(record("req1", expiresAt: t0))
        try archive.put(record("req2", expiresAt: t0 + 10_000_000))
        try archive.purge(now: t0 + 604_800)
        #expect(try archive.all().count == 2)
        try archive.purge(now: t0 + 604_801)
        #expect(try archive.all().map(\.requestID) == ["req2"])

        // Putting the same card again replaces it.
        var changed = record("req2", expiresAt: t0 + 10_000_000)
        changed.state = .approved
        try archive.put(changed)
        #expect(try archive.all() == [changed])

        try archive.clear(now: t0 + 10)
        #expect(try archive.all().isEmpty)
    }

    @Test func creating_a_record_never_replaces_one() async throws {
        let archive = CardArchive(directory: try scratchDirectory())
        let original = record("r1", expiresAt: t0 + 100)
        #expect(try archive.create(original))
        var other = original
        other.cardBytes = Data([9, 9])
        other.state = .answering
        other.pendingAnswer = Data([7])
        #expect(try archive.create(other) == false)
        #expect(try archive.all() == [original])

        // No temporary file is left behind, and `put` still replaces on purpose.
        let files = try FileManager.default.contentsOfDirectory(atPath: archive.directoryPathForTests)
        #expect(files.count == 1)
        try archive.put(other)
        #expect(try archive.all() == [other])

        // Many creators at once: exactly one wins and its bytes stay.
        let fresh = CardArchive(directory: try scratchDirectory())
        let wins = await withTaskGroup(of: Bool.self) { group in
            for index in 0..<16 {
                group.addTask {
                    var mine = original
                    mine.cardBytes = Data([UInt8(index)])
                    return (try? fresh.create(mine)) ?? false
                }
            }
            var count = 0
            for await won in group where won { count += 1 }
            return count
        }
        #expect(wins == 1)
        #expect(try fresh.all().count == 1)
    }

    @Test func guarded_updates_do_not_lose_each_other() async throws {
        let archive = CardArchive(directory: try scratchDirectory())
        var start = record("r1", expiresAt: t0 + 100)
        start.receivedAt = 0
        _ = try archive.create(start)
        await withTaskGroup(of: Void.self) { group in
            for _ in 0..<50 {
                group.addTask {
                    _ = try? archive.update(hub: hubURL, inboxID: "inbox1", requestID: "r1", from: [.pending]) {
                        $0.receivedAt += 1
                    }
                }
            }
        }
        #expect(try archive.all().first?.receivedAt == 50)
        #expect(try archive.update(hub: hubURL, inboxID: "inbox1", requestID: "r1", from: [.approved]) { _ in } == nil)
    }

    @Test func purge_does_not_overflow_on_a_hostile_expiry() throws {
        let directory = try scratchDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let archive = CardArchive(directory: directory)
        try archive.put(record("hostile", expiresAt: UInt64.max))
        try archive.put(record("near", expiresAt: UInt64.max - 100))
        try archive.purge(now: t0 + 10_000_000)
        #expect(try archive.all().count == 2)
    }

    @Test func a_damaged_record_is_skipped_and_left_on_disk() throws {
        let directory = try scratchDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let archive = CardArchive(directory: directory)
        try archive.put(record("req1", expiresAt: t0))
        try archive.put(record("req2", expiresAt: t0))
        let file = try #require(
            FileManager.default.contentsOfDirectory(atPath: directory.path).sorted().first)
        #expect(file.count > 60)
        try Data("{".utf8).write(to: directory.appendingPathComponent(file))
        #expect(try archive.all().count == 1)
        // Purge and removal do not stop on it, and nothing deletes it.
        try archive.purge(now: t0 + 10_000_000)
        try archive.remove(hub: hubURL, inboxID: "inbox1")
        try archive.clear(now: t0 + 10)
        #expect(try archive.all().isEmpty)
        #expect(FileManager.default.fileExists(atPath: directory.appendingPathComponent(file).path))
    }

    @Test func badge_counts_waiting_requests() throws {
        let directory = try scratchDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let archive = CardArchive(directory: directory)
        for (id, state, expires) in [
            ("p1", CardState.pending, t0 + 100), ("p2", .pending, t0 + 100), ("old", .pending, t0 - 1),
            ("ok", .approved, t0 + 100),
        ] {
            var r = record(id, expiresAt: expires)
            r.state = state
            try archive.put(r)
        }
        #expect(try archive.waitingCount(now: t0) == 2)
        // A damaged file is skipped, not an error.
        try Data("{".utf8).write(to: directory.appendingPathComponent("damaged.json"))
        #expect(try archive.waitingCount(now: t0) == 2)
    }

    @Test func clearing_keeps_what_is_still_being_answered() throws {
        let archive = CardArchive(directory: try scratchDirectory())
        let states: [String: CardState] = [
            "pend": .pending, "ans": .answering, "appr": .approved, "den": .denied, "exp": .expired,
            "wd": .withdrawn, "ae": .answeredElsewhere, "note": .notice, "blk": .blocked,
        ]
        for (id, state) in states {
            var r = record(id, expiresAt: t0 + 100)
            r.state = state
            if state == .answering { r.pendingAnswer = Data([1]) }
            try archive.put(r)
        }
        try archive.clear(now: t0 + 10)
        #expect(Set(try archive.all().map(\.requestID)) == ["pend", "ans"])
        #expect(try archive.all().first { $0.requestID == "ans" }?.pendingAnswer == Data([1]))
    }

    @Test func clearing_removes_a_pending_record_whose_card_has_expired() throws {
        let archive = CardArchive(directory: try scratchDirectory())
        for (id, state) in [("live", CardState.pending), ("late", .pending), ("sending", .answering)] {
            var r = record(id, expiresAt: id == "late" ? t0 + 100 : t0 + 300)
            r.state = state
            if state == .answering { r.pendingAnswer = Data([1]) }
            try archive.put(r)
        }
        // At the expiry second the card can still be answered.
        try archive.clear(now: t0 + 100)
        #expect(Set(try archive.all().map(\.requestID)) == ["live", "late", "sending"])
        try archive.clear(now: t0 + 101)
        #expect(Set(try archive.all().map(\.requestID)) == ["live", "sending"])
        // An answer still being sent is kept even after its card expired: `resumePending` settles it.
        try archive.clear(now: t0 + 1_000)
        #expect(Set(try archive.all().map(\.requestID)) == ["sending"])
    }

    @Test func waiting_means_pending_and_not_expired() {
        let pending = record("w", expiresAt: t0 + 100)
        #expect(pending.isWaitingForAnswer(now: t0 + 100))
        #expect(!pending.isWaitingForAnswer(now: t0 + 101))
        var approved = pending
        approved.state = .approved
        #expect(!approved.isWaitingForAnswer(now: t0))
    }

    @Test func the_item_id_names_the_hub_the_inbox_and_the_request() {
        let stored = record("r1", expiresAt: t0 + 100)
        #expect(stored.itemID == "\(hubURL)/inbox1/r1")
        #expect(CardRecord.itemID(hub: hubURL, inboxID: "inbox1", requestID: "r1") == stored.itemID)
    }

    @Test func memory_secrets() throws {
        let store = MemorySecretStore()
        #expect(try store.read("relay.secret") == nil)
        try store.write("relay.secret", Data([1, 2]))
        #expect(try store.read("relay.secret") == Data([1, 2]))
        try store.write("relay.secret", Data([3]))
        #expect(try store.read("relay.secret") == Data([3]))
        try store.delete("relay.secret")
        #expect(try store.read("relay.secret") == nil)
        try store.delete("relay.secret")
    }
}
