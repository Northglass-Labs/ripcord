import CryptoKit
import Foundation
import RipcordCore
import Testing

@testable import RipcordKit

private let relayURL = "https://relay.example.net"
private func token(_ byte: UInt8) -> String { Base64URL.encode(Data(repeating: byte, count: 32)) }
private func inbox(_ byte: UInt8) -> String { Base64URL.encode(Data(repeating: byte, count: 16)) }
private let hubA = "https://hub-a.example.com"
private let hubB = "https://hub-b.example.com"
private let apns = String(repeating: "a1", count: 32)
private let newCapID = String(repeating: "ef", count: 32)
private let oldCapA = String(repeating: "ab", count: 32)
private let oldCapB = String(repeating: "cd", count: 32)
private let now: UInt64 = 1_800_000_000

private struct Fixture {
    let secrets = MemorySecretStore()
    let state: StateStore
    let archive: CardArchive

    /// `hubs` paired hubs, a relay secret, and (when `marker` is non-nil) the stored marker.
    init(hubs: Int = 1, marker: Data? = nil, checkedAt: UInt64? = nil, registered: Bool = true) throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("ripcord-upkeep-\(UUID().uuidString)")
        state = StateStore(directory: root.appendingPathComponent("state"))
        archive = CardArchive(directory: root.appendingPathComponent("cards"))
        var records: [HubRecord] = []
        for (index, hub) in [hubA, hubB].prefix(hubs).enumerated() {
            records.append(HubRecord(hub: hub, inboxID: inbox(UInt8(4 + index)), capID: index == 0 ? oldCapA : oldCapB))
            try secrets.write(SecretName.hubToken(hub), Data(token(UInt8(20 + index)).utf8))
        }
        var appState = AppState(deviceName: "Test iPhone", hubs: records)
        appState.relayCheckedAt = checkedAt
        try state.save(appState)
        if registered { try secrets.write(SecretName.relaySecret, Data(token(10).utf8)) }
        if let marker { try secrets.write(SecretName.relayApns, marker) }
    }

    var currentMarker: Data { RelayMarker.make(relayURL: relayURL, env: "sandbox", apnsToken: apns) }

    func context(env: String = "sandbox", secrets other: SecretStore? = nil) throws -> PhoneContext {
        PhoneContext(
            secrets: other ?? secrets, state: state, archive: archive, keys: SoftwareKeyFactory(),
            relay: try RelayClient(url: relayURL, session: StubProtocol.session()), session: StubProtocol.session(),
            apnsToken: { apns }, apnsEnv: env)
    }
}

/// A store that refuses the first write of one name, as a failed keychain write (or a crash at that point) would.
private final class FailingOnceSecretStore: SecretStore, @unchecked Sendable {
    private let inner: SecretStore
    private let name: String
    private let lock = NSLock()
    private var failed = false

    init(_ inner: SecretStore, failing name: String) {
        self.inner = inner
        self.name = name
    }

    func read(_ name: String) throws -> Data? { try inner.read(name) }
    func write(_ name: String, _ value: Data) throws {
        let fail = lock.withLock { () -> Bool in
            guard name == self.name, !failed else { return false }
            failed = true
            return true
        }
        if fail { throw StorageError.secureEnclaveUnavailable }
        try inner.write(name, value)
    }
    func delete(_ name: String) throws { try inner.delete(name) }
}

private let r5 = Reply.json(201, "{\"push_cap\":\"\(token(11))\",\"cap_id\":\"\(newCapID)\"}")
private let r2 = Reply.json(201, "{\"device_secret\":\"\(token(30))\"}")
private let ok204 = Reply.response(204)
private let notFound = Reply.json(404, "{\"error\":\"unknown_device\"}")
private let unauthorized = Reply.json(401, "{\"error\":\"unauthorized\"}")

extension StubbedNetwork {
@Suite struct RelayUpkeepTests {
    @Test func no_relay_secret_means_nothing_to_do() async throws {
        let f = try Fixture(registered: false)
        StubProtocol.script([])
        let outcome = await RelayUpkeep(context: try f.context()).run(apnsToken: apns, now: now)
        #expect(outcome == .notRegistered)
        #expect(StubProtocol.recorded.isEmpty)
    }

    @Test func unchanged_marker_within_seven_days_makes_no_call() async throws {
        let f = try Fixture(marker: Fixture.markerFor(), checkedAt: now - 3600)
        StubProtocol.script([])
        let outcome = await RelayUpkeep(context: try f.context()).run(apnsToken: apns, now: now)
        #expect(outcome == .current)
        #expect(StubProtocol.recorded.isEmpty)
    }

    @Test func a_changed_token_sends_r3_and_stores_the_marker() async throws {
        let old = RelayMarker.make(relayURL: relayURL, env: "sandbox", apnsToken: String(repeating: "11", count: 32))
        let f = try Fixture(marker: old, checkedAt: now - 60)
        StubProtocol.script([ok204])
        let outcome = await RelayUpkeep(context: try f.context()).run(apnsToken: apns, now: now)
        #expect(outcome == .confirmed)
        #expect(StubProtocol.recorded.map { "\($0.method) \($0.url)" } == ["PUT \(relayURL)/v1/devices"])
        #expect(StubProtocol.recorded[0].header("Authorization") == "Bearer \(token(10))")
        #expect(try f.secrets.read(SecretName.relayApns) == f.currentMarker)
        #expect(try f.state.load().relayCheckedAt == now)
    }

    @Test func a_changed_environment_sends_r3() async throws {
        let f = try Fixture(marker: Fixture.markerFor(env: "production"), checkedAt: now - 60)
        StubProtocol.script([ok204])
        let outcome = await RelayUpkeep(context: try f.context(env: "sandbox")).run(apnsToken: apns, now: now)
        #expect(outcome == .confirmed)
        #expect(StubProtocol.recorded.count == 1)
        #expect(try f.secrets.read(SecretName.relayApns) == f.currentMarker)
    }

    @Test func a_new_relay_url_triggers_r3_at_once() async throws {
        let old = RelayMarker.make(relayURL: "https://relay-old.example.net", env: "sandbox", apnsToken: apns)
        let f = try Fixture(marker: old, checkedAt: now - 3600)
        StubProtocol.script([ok204])
        let outcome = await RelayUpkeep(context: try f.context()).run(apnsToken: apns, now: now)
        #expect(outcome == .confirmed)
        #expect(StubProtocol.recorded.map { "\($0.method) \($0.url)" } == ["PUT \(relayURL)/v1/devices"])
        #expect(try f.secrets.read(SecretName.relayApns) == f.currentMarker)
    }

    @Test func a_week_old_confirmation_sends_r3() async throws {
        let f = try Fixture(marker: Fixture.markerFor(), checkedAt: now - 604_801)
        StubProtocol.script([ok204])
        #expect(await RelayUpkeep(context: try f.context()).run(apnsToken: apns, now: now) == .confirmed)
        #expect(StubProtocol.recorded.count == 1)
        #expect(try f.state.load().relayCheckedAt == now)
    }

    @Test func a_marker_without_a_confirmation_time_sends_r3() async throws {
        let f = try Fixture(marker: Fixture.markerFor(), checkedAt: nil)
        StubProtocol.script([ok204])
        #expect(await RelayUpkeep(context: try f.context()).run(apnsToken: apns, now: now) == .confirmed)
    }

    @Test func a_failure_while_storing_the_new_registration_leaves_every_hub_waiting() async throws {
        let f = try Fixture(hubs: 2, marker: Fixture.markerFor(), checkedAt: now - 604_801)
        // R3 says the relay forgot this phone and R2 registers again; then storing the marker fails.
        StubProtocol.script([notFound, r2])
        let failing = FailingOnceSecretStore(f.secrets, failing: SecretName.relayApns)
        #expect(await RelayUpkeep(context: try f.context(secrets: failing)).run(apnsToken: apns, now: now) == .unavailable)
        // Both hubs hold a capability of the forgotten registration, and the state says so.
        #expect(try f.state.load().hubs.map(\.capPending) == [true, true])
        // The next run confirms the registration it finds and moves both hubs, instead of reporting it current.
        StubProtocol.script([ok204, r5, ok204, r5, ok204])
        #expect(await RelayUpkeep(context: try f.context()).run(apnsToken: apns, now: now + 60) == .reregistered(moved: 2, failed: 0))
        #expect(try f.state.load().hubs.map(\.capID) == [newCapID, newCapID])
    }

    @Test func a_forgotten_registration_registers_again_and_moves_every_hub() async throws {
        let f = try Fixture(hubs: 2, marker: Fixture.markerFor(), checkedAt: now - 604_801)
        StubProtocol.script([notFound, r2, r5, ok204, r5, ok204])
        let outcome = await RelayUpkeep(context: try f.context()).run(apnsToken: apns, now: now)
        #expect(outcome == .reregistered(moved: 2, failed: 0))
        let inboxA = inbox(4), inboxB = inbox(5)
        #expect(StubProtocol.recorded.map { "\($0.method) \($0.url)" } == [
            "PUT \(relayURL)/v1/devices", "POST \(relayURL)/v1/devices",
            "POST \(relayURL)/v1/caps", "PUT \(hubA)/v1/inboxes/\(inboxA)/device",
            "POST \(relayURL)/v1/caps", "PUT \(hubB)/v1/inboxes/\(inboxB)/device",
        ])
        #expect(StubProtocol.recorded[2].header("Authorization") == "Bearer \(token(30))")
        #expect(StubProtocol.recorded[3].header("Authorization") == "Bearer \(token(20))")
        #expect(StubProtocol.recorded[3].bodyText == "{\"push_cap\":\"\(token(11))\"}")
        #expect(StubProtocol.recorded[5].header("Authorization") == "Bearer \(token(21))")
        let saved = try f.state.load()
        #expect(saved.hubs.map(\.capID) == [newCapID, newCapID])
        #expect(saved.relayCheckedAt == now)
        #expect(try f.secrets.read(SecretName.relaySecret) == Data(token(30).utf8))
        #expect(try f.secrets.read(SecretName.relayApns) == f.currentMarker)
    }

    @Test func a_hub_that_refuses_the_new_capability_keeps_its_record() async throws {
        let f = try Fixture(hubs: 2, marker: Fixture.markerFor(), checkedAt: now - 604_801)
        StubProtocol.script([unauthorized, r2, r5, .json(503, "{}"), ok204, r5, ok204])
        let outcome = await RelayUpkeep(context: try f.context()).run(apnsToken: apns, now: now)
        #expect(outcome == .reregistered(moved: 1, failed: 1))
        #expect(StubProtocol.recorded.map { "\($0.method) \($0.url)" }[4] == "DELETE \(relayURL)/v1/caps/\(newCapID)")
        let saved = try f.state.load()
        #expect(saved.hubs[0].capID == oldCapA)
        #expect(saved.hubs[0].capPending == true)
        #expect(saved.hubs[1].capID == newCapID)
        #expect(saved.hubs[1].capPending == nil)
    }

    @Test func a_hub_that_failed_once_is_retried_on_the_next_run() async throws {
        let f = try Fixture(hubs: 2, marker: Fixture.markerFor(), checkedAt: now - 604_801)
        StubProtocol.script([notFound, r2, r5, .json(503, "{}"), ok204, r5, ok204])
        let first = await RelayUpkeep(context: try f.context()).run(apnsToken: apns, now: now)
        #expect(first == .reregistered(moved: 1, failed: 1))
        #expect(try f.state.load().hubs.map(\.capPending) == [true, nil])

        // Registration is current, yet the waiting hub is retried: R5 then H13 for hub A only.
        StubProtocol.script([r5, ok204])
        let second = await RelayUpkeep(context: try f.context()).run(apnsToken: apns, now: now + 60)
        #expect(second == .reregistered(moved: 1, failed: 0))
        #expect(StubProtocol.recorded.map { "\($0.method) \($0.url)" } == [
            "POST \(relayURL)/v1/caps", "PUT \(hubA)/v1/inboxes/\(inbox(4))/device",
        ])
        #expect(try f.state.load().hubs.map(\.capPending) == [nil, nil])
        #expect(try f.state.load().hubs[0].capID == newCapID)

        StubProtocol.script([])
        #expect(await RelayUpkeep(context: try f.context()).run(apnsToken: apns, now: now + 120) == .current)
        #expect(StubProtocol.recorded.isEmpty)
    }

    @Test func a_hub_that_stays_down_is_retried_every_run() async throws {
        let f = try Fixture(hubs: 1, marker: Fixture.markerFor(), checkedAt: now - 604_801)
        StubProtocol.script([notFound, r2, r5, .fail(.timedOut), ok204])
        #expect(
            await RelayUpkeep(context: try f.context()).run(apnsToken: apns, now: now)
                == .reregistered(moved: 0, failed: 1))
        for run in 1...3 {
            StubProtocol.script([r5, .fail(.cannotConnectToHost), ok204])
            let outcome = await RelayUpkeep(context: try f.context()).run(apnsToken: apns, now: now + UInt64(run))
            #expect(outcome == .reregistered(moved: 0, failed: 1))
            #expect(StubProtocol.recorded.count == 3)
            let saved = try f.state.load()
            #expect(saved.hubs.map(\.capPending) == [true])
            #expect(saved.hubs[0].capID == oldCapA)
        }
    }

    @Test func a_hub_that_answers_401_to_the_new_capability_is_forgotten() async throws {
        let f = try Fixture(hubs: 2, marker: Fixture.markerFor(), checkedAt: now - 604_801)
        StubProtocol.script([notFound, r2, r5, unauthorized, ok204, r5, ok204])
        let outcome = await RelayUpkeep(context: try f.context()).run(apnsToken: apns, now: now)
        #expect(outcome == .reregistered(moved: 1, failed: 0))
        #expect(try f.state.load().hubs.map(\.hub) == [hubB])
        #expect(try f.secrets.read(SecretName.hubToken(hubA)) == nil)
        #expect(try f.secrets.read(SecretName.hubKeys(hubA)) == nil)
    }

    @Test(arguments: [401, 404])
    func a_new_relay_that_does_not_know_the_old_secret_gets_every_hub_moved(status: Int) async throws {
        let old = RelayMarker.make(relayURL: "https://relay-old.example.net", env: "sandbox", apnsToken: apns)
        let f = try Fixture(hubs: 2, marker: old, checkedAt: now - 3600)
        StubProtocol.script([.json(status, "{\"error\":\"x\"}"), r2, r5, ok204, r5, ok204])
        let outcome = await RelayUpkeep(context: try f.context()).run(apnsToken: apns, now: now)
        #expect(outcome == .reregistered(moved: 2, failed: 0))
        let saved = try f.state.load()
        #expect(saved.hubs.map(\.capID) == [newCapID, newCapID])
        #expect(saved.hubs.map(\.capPending) == [nil, nil])
        #expect(try f.secrets.read(SecretName.relaySecret) == Data(token(30).utf8))
        #expect(try f.secrets.read(SecretName.relayApns) == f.currentMarker)
        // The next run has nothing left to do.
        StubProtocol.script([])
        #expect(await RelayUpkeep(context: try f.context()).run(apnsToken: apns, now: now + 60) == .current)
    }

    @Test(arguments: [204, 401, 404])
    func an_abandoned_registration_is_removed(status: Int) async throws {
        let f = try Fixture(hubs: 0, marker: Fixture.markerFor(), checkedAt: now - 86_400)
        StubProtocol.script([status == 204 ? ok204 : .json(status, "{\"error\":\"x\"}")])
        let outcome = await RelayUpkeep(context: try f.context()).run(apnsToken: apns, now: now)
        #expect(outcome == .notRegistered)
        #expect(StubProtocol.recorded.map { "\($0.method) \($0.url)" } == ["DELETE \(relayURL)/v1/devices"])
        #expect(try f.secrets.read(SecretName.relaySecret) == nil)
        #expect(try f.secrets.read(SecretName.relayApns) == nil)
    }

    @Test func an_abandoned_registration_that_cannot_be_removed_is_kept_and_retried() async throws {
        let f = try Fixture(hubs: 0, marker: Fixture.markerFor(), checkedAt: now - 86_400)
        for run in 0..<2 {
            StubProtocol.script([.fail(.notConnectedToInternet)])
            let outcome = await RelayUpkeep(context: try f.context()).run(apnsToken: apns, now: now + UInt64(run))
            #expect(outcome == .unavailable)
            #expect(StubProtocol.recorded.map { "\($0.method) \($0.url)" } == ["DELETE \(relayURL)/v1/devices"])
            #expect(try f.secrets.read(SecretName.relaySecret) == Data(token(10).utf8))
        }
        StubProtocol.script([ok204])
        #expect(await RelayUpkeep(context: try f.context()).run(apnsToken: apns, now: now + 5) == .notRegistered)
        #expect(try f.secrets.read(SecretName.relaySecret) == nil)
    }

    @Test func a_registration_with_no_hub_yet_is_left_alone_while_pairing() async throws {
        let f = try Fixture(hubs: 0, marker: Fixture.markerFor(), checkedAt: now - 60)
        StubProtocol.script([])
        #expect(await RelayUpkeep(context: try f.context()).run(apnsToken: apns, now: now) == .current)
        #expect(StubProtocol.recorded.isEmpty)
    }

    @Test func a_pending_hub_whose_inbox_is_gone_is_forgotten() async throws {
        let f = try Fixture(hubs: 2, marker: Fixture.markerFor(), checkedAt: now - 604_801)
        StubProtocol.script([notFound, r2, r5, notFound, ok204, r5, ok204])
        let outcome = await RelayUpkeep(context: try f.context()).run(apnsToken: apns, now: now)
        #expect(outcome == .reregistered(moved: 1, failed: 0))
        let saved = try f.state.load()
        #expect(saved.hubs.map(\.hub) == [hubB])
        #expect(try f.secrets.read(SecretName.hubToken(hubA)) == nil)
    }

    @Test func a_network_failure_changes_nothing() async throws {
        let f = try Fixture(marker: Fixture.markerFor(), checkedAt: now - 604_801)
        StubProtocol.script([.fail(.timedOut)])
        let outcome = await RelayUpkeep(context: try f.context()).run(apnsToken: apns, now: now)
        #expect(outcome == .unavailable)
        #expect(try f.secrets.read(SecretName.relayApns) == f.currentMarker)
        #expect(try f.state.load().relayCheckedAt == now - 604_801)
        #expect(try f.secrets.read(SecretName.relaySecret) == Data(token(10).utf8))
    }

    @Test func registering_again_that_fails_changes_nothing() async throws {
        let f = try Fixture(marker: Fixture.markerFor(), checkedAt: now - 604_801)
        StubProtocol.script([notFound, .fail(.notConnectedToInternet)])
        #expect(await RelayUpkeep(context: try f.context()).run(apnsToken: apns, now: now) == .unavailable)
        #expect(try f.secrets.read(SecretName.relaySecret) == Data(token(10).utf8))
        #expect(try f.state.load().hubs.first?.capID == oldCapA)
    }

    @Test func pairing_stores_the_marker_with_the_relay_url() async throws {
        let f = try Fixture(hubs: 0, registered: false)
        let hub = "https://hub-new.example.com"
        let pairingID = Base64URL.encode(Data(repeating: 3, count: 16))
        let key = P256.Signing.PrivateKey().publicKey.x963Representation
        let uri =
            "ripcord://pair?v=1&hub=\(hub)&p=\(pairingID)&s=\(Base64URL.encode(Data(repeating: 7, count: 32)))"
            + "&spk=\(Base64URL.encode(key))"
        let claim =
            "{\"inbox_id\":\"\(inbox(4))\",\"device_token\":\"\(token(12))\",\"sender_name\":\"x\","
            + "\"expires_at\":\(UInt64(Date().timeIntervalSince1970) + 600)}"
        StubProtocol.script([r2, r5, .json(200, claim)])
        _ = try await PairingSession(invite: try Invite.parse(uri), context: try f.context()).claim()
        #expect(try f.secrets.read(SecretName.relayApns) == f.currentMarker)
        #expect(String(decoding: f.currentMarker, as: UTF8.self) == "\(relayURL) sandbox:\(apns)")
    }
}
}

private extension Fixture {
    static func markerFor(env: String = "sandbox") -> Data {
        RelayMarker.make(relayURL: relayURL, env: env, apnsToken: apns)
    }
}

