import CryptoKit
import Foundation
import RipcordCore
import Testing

@testable import RipcordKit

private let hub = "https://hub.example.com"
private let relayURL = "https://relay.example.com"
private func token(_ byte: UInt8) -> String { Base64URL.encode(Data(repeating: byte, count: 32)) }
private let pairingID = Base64URL.encode(Data(repeating: 3, count: 16))
private let inboxID = Base64URL.encode(Data(repeating: 4, count: 16))
private let senderID = Base64URL.encode(Data(repeating: 5, count: 16))
private let pairingSecret = Data(repeating: 7, count: 32)
private let capID = String(repeating: "ab", count: 32)
private let oldCapID = String(repeating: "cd", count: 32)
private let fakeAPNs = String(repeating: "0", count: 64)

/// `DispatchSemaphore.wait` is unavailable from async code; the stub's thread and a detached task are fine.
private func blockUntilSignalled(_ semaphore: DispatchSemaphore) -> Bool {
    semaphore.wait(timeout: .now() + 10) == .success
}

private func now() -> UInt64 { UInt64(Date().timeIntervalSince1970) }

/// An iPhone on which neither Face ID nor Touch ID is set up.
private struct NoBiometryKeyFactory: KeyFactory {
    func create() throws -> (KeySet, handles: Data) { throw StorageError.biometryNotSetUp }
    func restore(handles: Data) throws -> KeySet { try SoftwareKeyFactory().restore(handles: handles) }
    func restoreDecryptor(handles: Data) throws -> CardDecryptor {
        try SoftwareKeyFactory().restoreDecryptor(handles: handles)
    }
}

private struct Fixture {
    let secrets = MemorySecretStore()
    let state: StateStore
    let archive: CardArchive
    let senderKey = P256.Signing.PrivateKey()

    init() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("ripcord-flow-\(UUID().uuidString)")
        state = StateStore(directory: root.appendingPathComponent("state"))
        archive = CardArchive(directory: root.appendingPathComponent("cards"))
        try state.save(AppState(deviceName: "Test iPhone"))
    }

    var invite: Invite {
        get throws {
            let uri =
                "ripcord://pair?v=1&hub=\(hub)&p=\(pairingID)&s=\(Base64URL.encode(pairingSecret))"
                + "&spk=\(Base64URL.encode(senderKey.publicKey.x963Representation))"
            return try Invite.parse(uri)
        }
    }

    func context(apns: String? = fakeAPNs, keys: KeyFactory = SoftwareKeyFactory()) throws -> PhoneContext {
        PhoneContext(
            secrets: secrets, state: state, archive: archive, keys: keys,
            relay: try RelayClient(url: relayURL, session: StubProtocol.session()), session: StubProtocol.session(),
            apnsToken: { apns }, apnsEnv: "sandbox")
    }

    /// The transcript for the keys the phone stored for this hub.
    func transcript() throws -> Data {
        let handles = try #require(try secrets.read(SecretName.hubKeys(hub)))
        let keys = try SoftwareKeyFactory().restore(handles: handles).publicKeys
        return RipcordCore.transcript(pairingID: pairingID, hub: hub, sender: try invite.sender, device: keys)
    }
}

private func confirmMAC(_ transcript: Data) -> Data {
    Data(HMAC<SHA256>.authenticationCode(for: Data("confirm".utf8) + transcript, using: SymmetricKey(data: pairingSecret)))
}

private func claimJSON(inbox: String = inboxID, device: String?) -> String {
    let tokenPart = device.map { "\"device_token\":\"\($0)\"," } ?? ""
    return "{\"inbox_id\":\"\(inbox)\",\(tokenPart)\"sender_name\":\"studio mac\",\"expires_at\":\(now() + 600)}"
}

private func viewJSON(_ state: String, mac: Data? = nil, expires: UInt64? = nil) -> String {
    var text =
        "{\"state\":\"\(state)\",\"expires_at\":\(expires ?? now() + 600),\"inbox_id\":\"\(inboxID)\","
        + "\"sender_name\":\"studio mac\""
    if let mac { text += ",\"sender_id\":\"\(senderID)\",\"confirm_mac\":\"\(Base64URL.encode(mac))\"" }
    return text + "}"
}

private let r2 = Reply.json(201, "{\"device_secret\":\"\(token(10))\"}")
private let r5 = Reply.json(201, "{\"push_cap\":\"\(token(11))\",\"cap_id\":\"\(capID)\"}")
private let none204 = Reply.response(204)

extension StubbedNetwork {
@Suite struct PairingFlowTests {
    @Test func new_inbox_pairing() async throws {
        let f = try Fixture()
        StubProtocol.script([r2, r5, .json(200, claimJSON(device: token(12)))])
        let session = PairingSession(invite: try f.invite, context: try f.context())
        let code = try await session.claim()

        let transcript = try f.transcript()
        #expect(code == pairingCode(transcript: transcript))
        #expect(code.count == 6)

        let seen = StubProtocol.recorded
        #expect(seen.map { "\($0.method) \($0.url)" } == [
            "POST \(relayURL)/v1/devices", "POST \(relayURL)/v1/caps", "POST \(hub)/v1/pairings/\(pairingID)/claim",
        ])
        #expect(seen[0].bodyText == "{\"apns_token\":\"\(fakeAPNs)\",\"env\":\"sandbox\"}")
        #expect(seen[1].header("Authorization") == "Bearer \(token(10))")
        #expect(seen[2].header("Authorization") == nil)
        #expect(seen[2].bodyText.contains("\"push_cap\":\"\(token(11))\""))
        #expect(seen[2].bodyText.contains("\"device_name\":\"Test iPhone\""))
        let mac = pairingMAC(secret: pairingSecret, transcript: transcript)
        #expect(seen[2].bodyText.contains("\"mac\":\"\(Base64URL.encode(mac))\""))

        StubProtocol.script([.json(200, viewJSON("confirmed", mac: confirmMAC(transcript)))])
        let sender = try await session.waitForConfirmation()
        let h4 = try #require(StubProtocol.recorded.first)
        #expect(h4.url == "\(hub)/v1/pairings/\(pairingID)?wait=25")
        #expect(h4.header("Authorization") == "Bearer \(token(12))")
        #expect(h4.timeout == 40)

        #expect(sender.senderID == senderID)
        #expect(sender.name == "studio mac")
        #expect(sender.spk == (try f.invite.sender.sec1))
        let saved = try f.state.load()
        #expect(saved.hubs == [HubRecord(hub: hub, inboxID: inboxID, capID: capID)])
        #expect(saved.senders == [sender])
        #expect(try f.secrets.read(SecretName.hubToken(hub)) == Data(token(12).utf8))
        #expect(try f.secrets.read(SecretName.relaySecret) == Data(token(10).utf8))
        #expect(try f.secrets.read(SecretName.hubKeys(hub)) != nil)
    }

    @Test func bad_confirm_macs_store_nothing() async throws {
        let f = try Fixture()
        StubProtocol.script([r2, r5, .json(200, claimJSON(device: token(12)))])
        let session = PairingSession(invite: try f.invite, context: try f.context())
        _ = try await session.claim()
        var mac = confirmMAC(try f.transcript())
        mac[0] ^= 1
        StubProtocol.script([.json(200, viewJSON("confirmed", mac: mac)), none204, none204])
        await #expect(throws: PairingError.badConfirmMAC) { try await session.waitForConfirmation() }
        #expect(StubProtocol.recorded.map { "\($0.method) \($0.url)" } == [
            "GET \(hub)/v1/pairings/\(pairingID)?wait=25", "DELETE \(hub)/v1/inboxes/\(inboxID)",
            "DELETE \(relayURL)/v1/caps/\(capID)",
        ])
        let saved = try f.state.load()
        #expect(saved.senders.isEmpty)
        #expect(saved.hubs.isEmpty)
        #expect(try f.secrets.read(SecretName.hubToken(hub)) == nil)
        #expect(try f.secrets.read(SecretName.hubKeys(hub)) == nil)
    }

    @Test func a_cancel_during_the_claim_takes_the_new_inbox_back() async throws {
        let f = try Fixture()
        // The hub reads the claim, then holds its answer until the test lets it go.
        let seen = DispatchSemaphore(value: 0)
        let release = DispatchSemaphore(value: 0)
        StubProtocol.script([r2, r5, .json(200, claimJSON(device: token(12))), none204, none204]) { request in
            guard request.url.hasSuffix("/claim") else { return }
            seen.signal()
            _ = blockUntilSignalled(release)
        }
        let session = PairingSession(invite: try f.invite, context: try f.context())
        // However the test ends, the held claim is let go: the stub's thread must never stay blocked.
        defer { release.signal() }
        let claim = Task { try await session.claim() }
        #expect(await Task.detached { blockUntilSignalled(seen) }.value)
        // The claim is in flight and `claimed` is not set yet.
        await session.cancel()
        release.signal()
        await #expect(throws: CancellationError.self) { try await claim.value }

        #expect(StubProtocol.recorded.map { "\($0.method) \($0.url)" } == [
            "POST \(relayURL)/v1/devices", "POST \(relayURL)/v1/caps", "POST \(hub)/v1/pairings/\(pairingID)/claim",
            "POST \(hub)/v1/pairings/\(pairingID)/decline", "DELETE \(relayURL)/v1/caps/\(capID)",
        ])
        let saved = try f.state.load()
        #expect(saved.hubs.isEmpty)
        #expect(saved.senders.isEmpty)
        #expect(try f.secrets.read(SecretName.hubToken(hub)) == nil)
        #expect(try f.secrets.read(SecretName.hubKeys(hub)) == nil)
        // A session that was cancelled cannot be used again.
        await #expect(throws: PairingError.store("no pairing in progress")) { try await session.waitForConfirmation() }
    }

    @Test func an_old_sessions_rollback_leaves_a_newer_pairing_to_the_same_hub_alone() async throws {
        let f = try Fixture()
        StubProtocol.script([r2, r5, .json(200, claimJSON(device: token(12)))])
        let old = PairingSession(invite: try f.invite, context: try f.context())
        _ = try await old.claim()
        // A newer pairing to the same hub has stored its own inbox, token and keys since.
        let newerInbox = Base64URL.encode(Data(repeating: 8, count: 16))
        try f.secrets.write(SecretName.hubToken(hub), Data(token(13).utf8))
        try f.secrets.write(SecretName.hubKeys(hub), Data([9, 9]))
        try f.state.save(AppState(deviceName: "Test iPhone", hubs: [HubRecord(hub: hub, inboxID: newerInbox, capID: oldCapID)]))

        StubProtocol.script([none204, none204])
        await old.cancel()

        let saved = try f.state.load()
        #expect(saved.hubs == [HubRecord(hub: hub, inboxID: newerInbox, capID: oldCapID)])
        #expect(try f.secrets.read(SecretName.hubToken(hub)) == Data(token(13).utf8))
        #expect(try f.secrets.read(SecretName.hubKeys(hub)) == Data([9, 9]))
        // Its own capability is still revoked.
        #expect(StubProtocol.recorded.map { "\($0.method) \($0.url)" }.contains("DELETE \(relayURL)/v1/caps/\(capID)"))
    }

    @Test func a_cancel_before_the_claim_starts_claims_nothing() async throws {
        let f = try Fixture()
        StubProtocol.script([])
        let session = PairingSession(invite: try f.invite, context: try f.context())
        await session.cancel()
        await #expect(throws: CancellationError.self) { try await session.claim() }
        #expect(StubProtocol.recorded.isEmpty)
    }

    @Test func declined_pairings_store_nothing() async throws {
        let f = try Fixture()
        StubProtocol.script([r2, r5, .json(200, claimJSON(device: token(12)))])
        let session = PairingSession(invite: try f.invite, context: try f.context())
        _ = try await session.claim()
        StubProtocol.script([.json(200, viewJSON("declined")), none204])
        await #expect(throws: PairingError.declined) { try await session.waitForConfirmation() }
        let saved = try f.state.load()
        #expect(saved.senders.isEmpty)
        #expect(saved.hubs.isEmpty)
        #expect(StubProtocol.recorded.last?.method == "DELETE")
        #expect(StubProtocol.recorded.last?.url == "\(relayURL)/v1/caps/\(capID)")
    }

    @Test func expired_slots_are_reported() async throws {
        let f = try Fixture()
        StubProtocol.script([r2, r5, .json(200, claimJSON(device: token(12)))])
        let session = PairingSession(invite: try f.invite, context: try f.context())
        _ = try await session.claim()
        StubProtocol.script([.json(404, "{\"error\":\"not_found\"}"), none204])
        await #expect(throws: PairingError.expired) { try await session.waitForConfirmation() }
        #expect(try f.state.load().senders.isEmpty)

        let g = try Fixture()
        StubProtocol.script([r2, r5, .json(200, claimJSON(device: token(12)))])
        let late = PairingSession(invite: try g.invite, context: try g.context())
        _ = try await late.claim()
        StubProtocol.script([.json(200, viewJSON("claimed", expires: now() - 5)), none204])
        await #expect(throws: PairingError.expired) { try await late.waitForConfirmation() }
        #expect(try g.state.load().senders.isEmpty)
    }

    @Test func no_apns_token_means_no_pairing() async throws {
        let f = try Fixture()
        StubProtocol.script([])
        let session = PairingSession(invite: try f.invite, context: try f.context(apns: nil))
        await #expect(throws: PairingError.noRelayToken) { try await session.claim() }
        #expect(StubProtocol.recorded.isEmpty)
    }

    /// The slot stays open, so the same code works once Face ID is set up.
    @Test func without_face_id_or_touch_id_pairing_says_so_and_leaves_the_slot_alone() async throws {
        let f = try Fixture()
        StubProtocol.script([.json(201, "{\"device_secret\":\"\(token(30))\"}")])
        let session = PairingSession(invite: try f.invite, context: try f.context(keys: NoBiometryKeyFactory()))
        await #expect(throws: PairingError.biometryNotSetUp) { try await session.claim() }
        #expect(!StubProtocol.recorded.contains { $0.url.hasPrefix(hub) })
        #expect(try f.state.load().senders.isEmpty)
    }

    @Test func stale_tokens_start_a_new_inbox() async throws {
        let f = try Fixture()
        let (_, handles) = try SoftwareKeyFactory().create()
        try f.secrets.write(SecretName.relaySecret, Data(token(10).utf8))
        try f.secrets.write(SecretName.relayApns, RelayMarker.make(relayURL: relayURL, env: "sandbox", apnsToken: fakeAPNs))
        try f.secrets.write(SecretName.hubToken(hub), Data(token(20).utf8))
        try f.secrets.write(SecretName.hubKeys(hub), handles)
        let oldSender = SenderRecord(
            hub: hub, inboxID: Base64URL.encode(Data(repeating: 8, count: 16)), senderID: senderID, name: "old",
            spk: try f.invite.sender.sec1, pairedAt: 1)
        try f.state.save(
            AppState(
                deviceName: "Test iPhone",
                hubs: [HubRecord(hub: hub, inboxID: oldSender.inboxID, capID: oldCapID)], senders: [oldSender]))

        StubProtocol.script([
            .json(404, "{\"error\":\"not_found\"}"), .json(404, "{\"error\":\"not_found\"}"), none204, r5,
            .json(200, claimJSON(device: token(12))),
        ])
        let session = PairingSession(invite: try f.invite, context: try f.context())
        let code = try await session.claim()
        let seen = StubProtocol.recorded
        #expect(seen.map { "\($0.method) \($0.url)" } == [
            "POST \(hub)/v1/pairings/\(pairingID)/claim", "GET \(hub)/v1/inboxes/\(oldSender.inboxID)/senders",
            "DELETE \(relayURL)/v1/caps/\(oldCapID)", "POST \(relayURL)/v1/caps",
            "POST \(hub)/v1/pairings/\(pairingID)/claim",
        ])
        #expect(seen[0].header("Authorization") == "Bearer \(token(20))")
        #expect(seen[0].bodyText.contains("\"inbox_id\":\"\(oldSender.inboxID)\""))
        #expect(seen[4].bodyText.contains("\"push_cap\":\"\(token(11))\""))

        let saved = try f.state.load()
        #expect(saved.hubs == [HubRecord(hub: hub, inboxID: inboxID, capID: capID)])
        #expect(saved.senders.isEmpty)
        #expect(try f.secrets.read(SecretName.hubToken(hub)) == Data(token(12).utf8))
        #expect(code == pairingCode(transcript: try f.transcript()))
    }

    @Test func existing_inboxes_are_joined() async throws {
        let f = try Fixture()
        let (_, handles) = try SoftwareKeyFactory().create()
        try f.secrets.write(SecretName.relaySecret, Data(token(10).utf8))
        try f.secrets.write(SecretName.relayApns, RelayMarker.make(relayURL: relayURL, env: "sandbox", apnsToken: fakeAPNs))
        try f.secrets.write(SecretName.hubToken(hub), Data(token(20).utf8))
        try f.secrets.write(SecretName.hubKeys(hub), handles)
        let record = HubRecord(hub: hub, inboxID: inboxID, capID: capID)
        try f.state.save(AppState(deviceName: "Test iPhone", hubs: [record], senders: []))

        StubProtocol.script([.json(200, claimJSON(device: nil))])
        let session = PairingSession(invite: try f.invite, context: try f.context())
        _ = try await session.claim()
        #expect(StubProtocol.recorded.count == 1)
        #expect(StubProtocol.recorded[0].header("Authorization") == "Bearer \(token(20))")
        #expect(StubProtocol.recorded[0].bodyText.contains("\"inbox_id\":\"\(inboxID)\""))

        StubProtocol.script([.json(200, viewJSON("confirmed", mac: confirmMAC(try f.transcript())))])
        let sender = try await session.waitForConfirmation()
        let saved = try f.state.load()
        #expect(saved.hubs == [record])
        #expect(saved.senders == [sender])
    }

    @Test func a_changed_apns_token_updates_the_relay() async throws {
        let f = try Fixture()
        try f.secrets.write(SecretName.relaySecret, Data(token(10).utf8))
        try f.secrets.write(SecretName.relayApns, RelayMarker.make(relayURL: relayURL, env: "sandbox", apnsToken: String(repeating: "1", count: 64)))
        StubProtocol.script([none204, r5, .json(200, claimJSON(device: token(12)))])
        let session = PairingSession(invite: try f.invite, context: try f.context())
        _ = try await session.claim()
        #expect(StubProtocol.recorded[0].method == "PUT")
        #expect(StubProtocol.recorded[0].url == "\(relayURL)/v1/devices")
        #expect(StubProtocol.recorded[0].header("Authorization") == "Bearer \(token(10))")
    }

    // MARK: A relay that forgot this phone

    private static let unauthorized = Reply.json(401, "{\"error\":\"unauthorized\"}")
    private static let r2New = Reply.json(201, "{\"device_secret\":\"\(token(30))\"}")

    private func staleRelayFixture() throws -> Fixture {
        let f = try Fixture()
        try f.secrets.write(SecretName.relaySecret, Data(token(10).utf8))
        try f.secrets.write(SecretName.relayApns, RelayMarker.make(relayURL: relayURL, env: "sandbox", apnsToken: String(repeating: "1", count: 64)))
        return f
    }

    @Test func a_relay_that_forgot_the_phone_is_registered_again_on_update() async throws {
        let f = try staleRelayFixture()
        StubProtocol.script([Self.unauthorized, Self.r2New, r5, .json(200, claimJSON(device: token(12)))])
        _ = try await PairingSession(invite: try f.invite, context: try f.context()).claim()
        #expect(StubProtocol.recorded.map { "\($0.method) \($0.url)" } == [
            "PUT \(relayURL)/v1/devices", "POST \(relayURL)/v1/devices", "POST \(relayURL)/v1/caps",
            "POST \(hub)/v1/pairings/\(pairingID)/claim",
        ])
        #expect(StubProtocol.recorded[1].bodyText == "{\"apns_token\":\"\(fakeAPNs)\",\"env\":\"sandbox\"}")
        #expect(StubProtocol.recorded[2].header("Authorization") == "Bearer \(token(30))")
        #expect(try f.secrets.read(SecretName.relaySecret) == Data(token(30).utf8))
        #expect(try f.secrets.read(SecretName.relayApns) == RelayMarker.make(relayURL: relayURL, env: "sandbox", apnsToken: fakeAPNs))
    }

    @Test func a_relay_that_forgot_the_phone_is_registered_again_on_a_new_cap() async throws {
        let f = try Fixture()
        try f.secrets.write(SecretName.relaySecret, Data(token(10).utf8))
        try f.secrets.write(SecretName.relayApns, RelayMarker.make(relayURL: relayURL, env: "sandbox", apnsToken: fakeAPNs))
        StubProtocol.script([Self.unauthorized, Self.r2New, r5, .json(200, claimJSON(device: token(12)))])
        _ = try await PairingSession(invite: try f.invite, context: try f.context()).claim()
        #expect(StubProtocol.recorded.map { "\($0.method) \($0.url)" } == [
            "POST \(relayURL)/v1/caps", "POST \(relayURL)/v1/devices", "POST \(relayURL)/v1/caps",
            "POST \(hub)/v1/pairings/\(pairingID)/claim",
        ])
        #expect(StubProtocol.recorded[2].header("Authorization") == "Bearer \(token(30))")
        #expect(try f.secrets.read(SecretName.relaySecret) == Data(token(30).utf8))
    }

    @Test func a_second_refusal_after_registering_again_is_an_error() async throws {
        let f = try staleRelayFixture()
        StubProtocol.script([Self.unauthorized, Self.r2New, Self.unauthorized])
        let session = PairingSession(invite: try f.invite, context: try f.context())
        do {
            _ = try await session.claim()
            Issue.record("pairing succeeded against a relay that refuses the phone")
        } catch {
            #expect(error as? PairingError == .relayRefused)
        }
        #expect(StubProtocol.recorded.map { "\($0.method) \($0.url)" } == [
            "PUT \(relayURL)/v1/devices", "POST \(relayURL)/v1/devices", "POST \(relayURL)/v1/caps",
        ])
    }

    // MARK: Joining an existing inbox

    private struct Joined {
        let f: Fixture
        let record: HubRecord
        let existing: SenderRecord
        let handles: Data

        init() throws {
            f = try Fixture()
            let (_, keyHandles) = try SoftwareKeyFactory().create()
            handles = keyHandles
            try f.secrets.write(SecretName.relaySecret, Data(token(10).utf8))
            try f.secrets.write(SecretName.relayApns, RelayMarker.make(relayURL: relayURL, env: "sandbox", apnsToken: fakeAPNs))
            try f.secrets.write(SecretName.hubToken(hub), Data(token(20).utf8))
            try f.secrets.write(SecretName.hubKeys(hub), handles)
            record = HubRecord(hub: hub, inboxID: inboxID, capID: capID)
            existing = SenderRecord(
                hub: hub, inboxID: inboxID, senderID: Base64URL.encode(Data(repeating: 9, count: 16)), name: "first",
                spk: try f.invite.sender.sec1, pairedAt: 1)
            try f.state.save(AppState(deviceName: "Test iPhone", hubs: [record], senders: [existing]))
        }

        func claim() async throws -> PairingSession {
            StubProtocol.script([.json(200, claimJSON(device: nil))])
            let session = PairingSession(invite: try f.invite, context: try f.context())
            _ = try await session.claim()
            return session
        }

        /// Everything the phone keeps is as it was, and no request revoked a cap or deleted an inbox.
        func expectUntouched() throws {
            let saved = try f.state.load()
            #expect(saved.hubs == [record])
            #expect(saved.senders == [existing])
            #expect(try f.secrets.read(SecretName.hubToken(hub)) == Data(token(20).utf8))
            #expect(try f.secrets.read(SecretName.hubKeys(hub)) == handles)
            let log = StubProtocol.recorded.map { "\($0.method) \($0.url)" }
            #expect(!log.contains { $0.hasPrefix("DELETE ") })
        }
    }

    @Test func a_declined_join_keeps_the_existing_pairing() async throws {
        let j = try Joined()
        let session = try await j.claim()
        StubProtocol.script([.json(200, viewJSON("declined"))])
        await #expect(throws: PairingError.declined) { try await session.waitForConfirmation() }
        try j.expectUntouched()
    }

    @Test func an_expired_join_keeps_the_existing_pairing() async throws {
        let j = try Joined()
        let session = try await j.claim()
        StubProtocol.script([.json(404, "{\"error\":\"not_found\"}")])
        await #expect(throws: PairingError.expired) { try await session.waitForConfirmation() }
        try j.expectUntouched()
    }

    @Test func a_bad_mac_on_a_join_keeps_the_existing_pairing() async throws {
        let j = try Joined()
        let session = try await j.claim()
        var mac = confirmMAC(try j.f.transcript())
        mac[0] ^= 1
        StubProtocol.script([.json(200, viewJSON("confirmed", mac: mac))])
        await #expect(throws: PairingError.badConfirmMAC) { try await session.waitForConfirmation() }
        try j.expectUntouched()
    }

    @Test func a_cancelled_join_keeps_the_existing_pairing() async throws {
        let j = try Joined()
        let session = try await j.claim()
        StubProtocol.script([none204])
        await session.cancel()
        #expect(StubProtocol.recorded.map { "\($0.method) \($0.url)" } == ["POST \(hub)/v1/pairings/\(pairingID)/decline"])
        try j.expectUntouched()
    }

    @Test func a_dead_invite_does_not_unpair_the_inbox() async throws {
        let j = try Joined()
        StubProtocol.script([.json(404, "{\"error\":\"not_found\"}"), .json(200, "{\"senders\":[]}")])
        let session = PairingSession(invite: try j.f.invite, context: try j.f.context())
        await #expect(throws: PairingError.expired) { try await session.claim() }
        #expect(StubProtocol.recorded.map { "\($0.method) \($0.url)" } == [
            "POST \(hub)/v1/pairings/\(pairingID)/claim", "GET \(hub)/v1/inboxes/\(inboxID)/senders",
        ])
        #expect(StubProtocol.recorded[1].header("Authorization") == "Bearer \(token(20))")
        try j.expectUntouched()
    }

    @Test func a_gone_inbox_starts_a_new_one() async throws {
        let j = try Joined()
        StubProtocol.script([
            .json(404, "{\"error\":\"not_found\"}"), .json(404, "{\"error\":\"not_found\"}"), none204, r5,
            .json(200, claimJSON(device: token(12))),
        ])
        let session = PairingSession(invite: try j.f.invite, context: try j.f.context())
        _ = try await session.claim()
        #expect(StubProtocol.recorded.map { "\($0.method) \($0.url)" } == [
            "POST \(hub)/v1/pairings/\(pairingID)/claim", "GET \(hub)/v1/inboxes/\(inboxID)/senders",
            "DELETE \(relayURL)/v1/caps/\(capID)", "POST \(relayURL)/v1/caps",
            "POST \(hub)/v1/pairings/\(pairingID)/claim",
        ])
        let saved = try j.f.state.load()
        #expect(saved.senders.isEmpty)
        #expect(saved.hubs.count == 1)
        #expect(try j.f.secrets.read(SecretName.hubToken(hub)) == Data(token(12).utf8))
    }

    @Test func an_unauthorized_join_starts_a_new_inbox() async throws {
        let j = try Joined()
        StubProtocol.script([.json(401, "{\"error\":\"unauthorized\"}"), none204, r5, .json(200, claimJSON(device: token(12)))])
        let session = PairingSession(invite: try j.f.invite, context: try j.f.context())
        _ = try await session.claim()
        #expect(StubProtocol.recorded.map { "\($0.method) \($0.url)" } == [
            "POST \(hub)/v1/pairings/\(pairingID)/claim", "DELETE \(relayURL)/v1/caps/\(capID)",
            "POST \(relayURL)/v1/caps", "POST \(hub)/v1/pairings/\(pairingID)/claim",
        ])
        #expect(try j.f.state.load().senders.isEmpty)
    }

    @Test func a_conflicting_join_keeps_the_existing_pairing() async throws {
        let j = try Joined()
        StubProtocol.script([.json(409, "{\"error\":\"slot_taken\"}")])
        let session = PairingSession(invite: try j.f.invite, context: try j.f.context())
        await #expect(throws: PairingError.network(.status(409, code: "slot_taken", retryAfter: nil))) {
            try await session.claim()
        }
        #expect(StubProtocol.recorded.count == 1)
        try j.expectUntouched()
    }

    @Test func a_probe_failure_keeps_the_existing_pairing() async throws {
        let j = try Joined()
        StubProtocol.script([.json(404, "{\"error\":\"not_found\"}"), .json(503, "{}")])
        let session = PairingSession(invite: try j.f.invite, context: try j.f.context())
        await #expect(throws: PairingError.network(.status(503, code: "http_503", retryAfter: nil))) {
            try await session.claim()
        }
        try j.expectUntouched()
    }

    private final class LockedFlag: @unchecked Sendable {
        private let lock = NSLock()
        private var flag = false
        var value: Bool { lock.withLock { flag } }
        func set() { lock.withLock { flag = true } }
    }

    /// A clock that sleeps instantly: each sleep moves "now" forward and is recorded.
    private final class FakeClock: @unchecked Sendable {
        private let lock = NSLock()
        private var offset: Double = 0
        private var slept: [Double] = []
        private let base: Double?
        /// A clock that starts at the real time and runs on the real clock, or, with `fixedAt`, one that moves only
        /// when something sleeps.
        init(fixedAt base: Double? = nil) { self.base = base }
        var sleeps: [Double] { lock.withLock { slept } }
        var timing: Timing {
            Timing(
                now: { [self] in lock.withLock { UInt64((base ?? Date().timeIntervalSince1970) + offset) } },
                sleep: { [self] seconds in
                    try Task.checkCancellation()
                    lock.withLock {
                        offset += seconds
                        slept.append(seconds)
                    }
                })
        }
    }

    private func claimed(_ f: Fixture, _ clock: FakeClock) async throws -> PairingSession {
        StubProtocol.script([r2, r5, .json(200, claimJSON(device: token(12)))])
        let session = PairingSession(invite: try f.invite, context: try f.context(), timing: clock.timing)
        _ = try await session.claim()
        return session
    }

    @Test func a_network_error_and_a_503_do_not_end_the_wait() async throws {
        let f = try Fixture()
        let clock = FakeClock()
        let session = try await claimed(f, clock)
        StubProtocol.script([
            .fail(.notConnectedToInternet), .json(503, "{}"),
            .json(200, viewJSON("confirmed", mac: confirmMAC(try f.transcript()))),
        ])
        let sender = try await session.waitForConfirmation()
        #expect(try f.state.load().senders == [sender])
        #expect(try f.state.load().hubs.count == 1)
        #expect(clock.sleeps == [1, 2])
        #expect(!StubProtocol.recorded.contains { $0.method == "DELETE" })
    }

    @Test func waiting_pauses_when_the_hub_answers_at_once() async throws {
        let f = try Fixture()
        let clock = FakeClock(fixedAt: Double(now()))
        let session = try await claimed(f, clock)
        StubProtocol.script([
            .json(200, viewJSON("claimed")), .json(200, viewJSON("claimed")), .json(200, viewJSON("claimed")),
            .json(200, viewJSON("confirmed", mac: confirmMAC(try f.transcript()))),
        ])
        _ = try await session.waitForConfirmation()
        #expect(clock.sleeps == [2, 2, 2])
    }

    /// A pairing whose first answers say `claimed`, with a slot that ends `left` seconds after the fixed clock.
    private func pauseRun(left: UInt64) async throws -> (clock: FakeClock, sleeps: [Double]) {
        let f = try Fixture()
        let start = UInt64(now())
        let clock = FakeClock(fixedAt: Double(start))
        let session = try await claimed(f, clock)
        StubProtocol.script([
            .json(200, viewJSON("claimed", expires: start + left)),
            .json(200, viewJSON("confirmed", mac: confirmMAC(try f.transcript()), expires: start + left)),
        ])
        _ = try await session.waitForConfirmation()
        return (clock, clock.sleeps)
    }

    @Test func the_pause_is_capped_at_the_slots_remaining_time() async throws {
        #expect(try await pauseRun(left: 1).sleeps == [1])
    }

    @Test func no_pause_when_the_slot_has_no_time_left_and_the_next_poll_happens() async throws {
        let run = try await pauseRun(left: 0)
        #expect(run.sleeps.isEmpty)
        #expect(StubProtocol.recorded.filter { $0.method == "GET" }.count == 2)
    }

    @Test func a_poll_that_took_two_seconds_does_not_pause() async throws {
        let f = try Fixture()
        // Every reading of this clock is 2 seconds after the last, so each poll "takes" 2 seconds.
        let lock = NSLock()
        nonisolated(unsafe) var t = now()
        nonisolated(unsafe) var slept: [Double] = []
        let timing = Timing(
            now: { lock.withLock { t += 2; return t } },
            sleep: { s in lock.withLock { slept.append(s) } })
        StubProtocol.script([r2, r5, .json(200, claimJSON(device: token(12)))])
        let session = PairingSession(invite: try f.invite, context: try f.context(), timing: timing)
        _ = try await session.claim()
        StubProtocol.script([
            .json(200, viewJSON("claimed")),
            .json(200, viewJSON("confirmed", mac: confirmMAC(try f.transcript()))),
        ])
        _ = try await session.waitForConfirmation()
        #expect(lock.withLock { slept }.isEmpty)
    }

    @Test func cancelling_during_the_pause_ends_the_wait_and_stores_no_sender() async throws {
        let f = try Fixture()
        let inPause = LockedFlag()
        let start = Double(now())
        let timing = Timing(
            now: { UInt64(start) },
            sleep: { _ in
                inPause.set()
                try await Task.sleep(for: .seconds(100))
            })
        StubProtocol.script([r2, r5, .json(200, claimJSON(device: token(12)))])
        let session = PairingSession(invite: try f.invite, context: try f.context(), timing: timing)
        _ = try await session.claim()
        StubProtocol.script([.json(200, viewJSON("claimed"))])
        let wait = Task { try await session.waitForConfirmation() }
        while !inPause.value { try await Task.sleep(for: .milliseconds(5)) }
        wait.cancel()
        await #expect(throws: CancellationError.self) { try await wait.value }
        #expect(try f.state.load().senders.isEmpty)
    }

    @Test func retry_after_is_honoured_and_capped_at_sixty_seconds() async throws {
        let f = try Fixture()
        let clock = FakeClock()
        let session = try await claimed(f, clock)
        StubProtocol.script([
            .json(429, "{}", headers: ["Retry-After": "7"]), .json(408, "{}", headers: ["Retry-After": "500"]),
            .json(200, viewJSON("confirmed", mac: confirmMAC(try f.transcript()))),
        ])
        _ = try await session.waitForConfirmation()
        #expect(clock.sleeps == [7, 60])
    }

    @Test func a_retry_pause_never_carries_the_phone_past_the_slot() async throws {
        let f = try Fixture()
        let start = Double(now())
        let clock = FakeClock(fixedAt: start)
        // A slot with 5 seconds left, and a hub that asks for 60.
        let claim = "{\"inbox_id\":\"\(inboxID)\",\"device_token\":\"\(token(12))\",\"sender_name\":\"studio mac\",\"expires_at\":\(UInt64(start) + 5)}"
        StubProtocol.script([r2, r5, .json(200, claim)])
        let session = PairingSession(invite: try f.invite, context: try f.context(), timing: clock.timing)
        _ = try await session.claim()
        StubProtocol.script([
            .json(429, "{}", headers: ["Retry-After": "60"]),
            .json(200, viewJSON("confirmed", mac: confirmMAC(try f.transcript()), expires: UInt64(start) + 5)),
        ])
        let sender = try await session.waitForConfirmation()
        // The pause ended at the slot's expiry, not 60 seconds later, so the confirmation was still read.
        #expect(clock.sleeps == [5])
        #expect(try f.state.load().senders == [sender])
    }

    /// A slot that expires at `expires` in the hub's reply, however large, never traps: the phone is never past it,
    /// so the wait goes on with its normal backoff (a far-future slot) and still reads the confirmation.
    @Test func a_huge_expiry_in_the_hub_reply_does_not_trap() async throws {
        for expires in [UInt64.max, UInt64(1) << 63] {
            let f = try Fixture()
            let clock = FakeClock()
            let session = try await claimed(f, clock)
            StubProtocol.script([
                .json(200, viewJSON("claimed", expires: expires)), .json(503, "{}"),
                .json(200, viewJSON("confirmed", mac: confirmMAC(try f.transcript()), expires: expires)),
            ])
            let sender = try await session.waitForConfirmation()
            #expect(clock.sleeps == [2, 1])
            #expect(try f.state.load().senders == [sender])
        }
    }

    @Test func a_retry_pause_is_at_least_one_second() async throws {
        let f = try Fixture()
        let start = Double(now())
        let clock = FakeClock(fixedAt: start)
        let claim = "{\"inbox_id\":\"\(inboxID)\",\"device_token\":\"\(token(12))\",\"sender_name\":\"studio mac\",\"expires_at\":\(UInt64(start))}"
        StubProtocol.script([r2, r5, .json(200, claim)])
        let session = PairingSession(invite: try f.invite, context: try f.context(), timing: clock.timing)
        _ = try await session.claim()
        StubProtocol.script([.fail(.timedOut), .json(200, viewJSON("confirmed", mac: confirmMAC(try f.transcript()), expires: UInt64(start) + 5))])
        _ = try? await session.waitForConfirmation()
        #expect(clock.sleeps == [1])
    }

    @Test func failures_until_the_slot_expires_end_as_expired_and_take_the_inbox_back() async throws {
        let f = try Fixture()
        let clock = FakeClock()
        let session = try await claimed(f, clock)
        StubProtocol.script(Array(repeating: Reply.fail(.timedOut), count: 200) + [none204])
        await #expect(throws: PairingError.expired) { try await session.waitForConfirmation() }
        #expect(try f.state.load().hubs.isEmpty)
        #expect(try f.state.load().senders.isEmpty)
        #expect(clock.sleeps.allSatisfy { $0 <= 15 })
        #expect(clock.sleeps.reduce(0, +) >= 600)
    }

    @Test func a_non_transient_error_is_final_at_once() async throws {
        let f = try Fixture()
        let clock = FakeClock()
        let session = try await claimed(f, clock)
        StubProtocol.script([.json(400, "{\"error\":\"bad_request\"}")])
        await #expect(throws: PairingError.network(.status(400, code: "bad_request", retryAfter: nil))) {
            try await session.waitForConfirmation()
        }
        #expect(StubProtocol.recorded.count == 1)
        #expect(clock.sleeps.isEmpty)
        // The claim is kept, so the caller can still cancel it.
        #expect(try f.state.load().hubs.count == 1)
    }

    @Test func a_hub_404_on_the_new_inbox_claim_is_an_expired_slot() async throws {
        let f = try Fixture()
        StubProtocol.script([r2, r5, .json(404, "{\"error\":\"not_found\"}"), none204])
        let session = PairingSession(invite: try f.invite, context: try f.context())
        await #expect(throws: PairingError.expired) { try await session.claim() }
        #expect(StubProtocol.recorded.last?.method == "DELETE")
        #expect(try f.state.load().hubs.isEmpty)
    }

    @Test func a_relay_refusal_is_its_own_error() async throws {
        let f = try Fixture()
        // A fresh registration whose first cap is refused.
        StubProtocol.script([r2, Self.unauthorized])
        let session = PairingSession(invite: try f.invite, context: try f.context())
        await #expect(throws: PairingError.relayRefused) { try await session.claim() }

        // Registering itself refused.
        let g = try Fixture()
        StubProtocol.script([.json(404, "{}")])
        await #expect(throws: PairingError.relayRefused) {
            try await PairingSession(invite: try g.invite, context: try g.context()).claim()
        }
    }
}
}
