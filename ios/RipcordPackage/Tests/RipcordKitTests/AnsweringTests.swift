import CryptoKit
import Foundation
import RipcordCore
import Testing

@testable import RipcordKit

private let hub = "https://hub.example.com"
private let relayURL = "https://relay.example.com"
private let inboxID = Base64URL.encode(Data(repeating: 4, count: 16))
private let senderID = Base64URL.encode(Data(repeating: 5, count: 16))
private let strangerID = Base64URL.encode(Data(repeating: 9, count: 16))
private let capID = String(repeating: "ab", count: 32)
private let deviceToken = Base64URL.encode(Data(repeating: 12, count: 32))
private let relaySecret = Base64URL.encode(Data(repeating: 10, count: 32))

/// T0, the vector cards' `created_at`.
private let t0: UInt64 = 1_795_581_172

/// The `unlock` and `biometric` cards of protocol/vectors/decision.json, byte for byte.
private let unlockCard =
    #"{"v":1,"kind":"approval","request_id":"AAECAwQFBgcICQoLDA0ODw","title":"Deploy café-api to production","body":"All the tests have run.","fields":[{"k":"Agent","v":"Claude"},{"k":"In","v":"~/code/web/cafe-api"}],"severity":"warning","actions":[{"id":"approve","label":"Approve","style":"default"},{"id":"deny","label":"Deny","style":"destructive"}],"auth":"unlock","source":{"sender":"studio mac"},"created_at":1795581172,"expires_at":1795581472}"#
private let biometricCard =
    #"{"v":1,"kind":"approval","request_id":"EBESExQVFhcYGRobHB0eHw","title":"Delete branch release/2026 on example/repo","severity":"critical","actions":[{"id":"approve","label":"Approve","style":"default"},{"id":"deny","label":"Deny","style":"destructive"}],"auth":"biometric","created_at":1795581172,"expires_at":1795581472}"#
private let noticeCard =
    #"{"v":1,"kind":"notice","request_id":"ICEiIyQlJicoKSorLC0uLw","title":"Nightly backup finished","severity":"info","actions":[],"auth":"none","created_at":1795581172,"expires_at":1795667572}"#

/// A paired phone with one hub, one trusted sender and a way to seal cards the way that sender would.
private struct Fixture {
    let secrets = MemorySecretStore()
    let state: StateStore
    let archive: CardArchive
    let senderKey = P256.Signing.PrivateKey()
    let keySet: KeySet

    init() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("ripcord-answer-\(UUID().uuidString)")
        state = StateStore(directory: root.appendingPathComponent("state"))
        archive = CardArchive(directory: root.appendingPathComponent("cards"))
        let (keys, handles) = try SoftwareKeyFactory().create()
        keySet = keys
        try secrets.write(SecretName.hubKeys(hub), handles)
        try secrets.write(SecretName.hubToken(hub), Data(deviceToken.utf8))
        try secrets.write(SecretName.relaySecret, Data(relaySecret.utf8))
        try state.save(
            AppState(
                deviceName: "Test iPhone", hubs: [HubRecord(hub: hub, inboxID: inboxID, capID: capID)],
                senders: [
                    SenderRecord(
                        hub: hub, inboxID: inboxID, senderID: senderID, name: "studio mac",
                        spk: senderKey.publicKey.x963Representation, pairedAt: t0)
                ]))
    }

    func context(keys: KeyFactory = SoftwareKeyFactory()) throws -> PhoneContext {
        PhoneContext(
            secrets: secrets, state: state, archive: archive, keys: keys,
            relay: try RelayClient(url: relayURL, session: StubProtocol.session()), session: StubProtocol.session(),
            apnsToken: { String(repeating: "0", count: 64) }, apnsEnv: "sandbox")
    }

    /// The envelope the sender would post for `cardText`.
    func seal(_ cardText: String, as sender: String = senderID) throws -> (enc: Data, ct: Data) {
        let bytes = Data(cardText.utf8)
        let card = try Card.parse(bytes)
        let signature = try senderKey.signature(
            for: cardSigningMessage(inboxID: inboxID, senderID: sender, cardBytes: bytes))
        let plaintext = msg([.bytes(bytes), .bytes(signature.rawRepresentation)])
        let recipient = try P256.KeyAgreement.PublicKey(x963Representation: keySet.kem.publicKey.sec1)
        var hpke = try HPKE.Sender(
            recipientKey: recipient, ciphersuite: .P256_SHA256_AES_GCM_256,
            info: cardInfo(inboxID: inboxID, senderID: sender))
        let ct = try hpke.seal(
            plaintext, authenticating: cardAAD(requestID: card.requestID, expiresAt: card.expiresAt))
        return (hpke.encapsulatedKey, ct)
    }

    /// H9 JSON for `cardText`.
    func stored(
        _ cardText: String, state: String = "pending", reason: String? = nil, sender: String = senderID
    ) throws -> String {
        let card = try Card.parse(Data(cardText.utf8))
        let (enc, ct) = try seal(cardText, as: sender)
        var text =
            "{\"request_id\":\"\(card.requestID)\",\"sender_id\":\"\(sender)\",\"kind\":\"\(card.kind.rawValue)\","
            + "\"created_at\":\(card.createdAt),\"expires_at\":\(card.expiresAt),\"state\":\"\(state)\""
        if let reason { text += ",\"cancel_reason\":\"\(reason)\"" }
        return text + ",\"enc\":\"\(Base64URL.encode(enc))\",\"ct\":\"\(Base64URL.encode(ct))\"}"
    }

    /// An H8 entry.
    func meta(_ cardText: String, sender: String = senderID) throws -> String {
        let card = try Card.parse(Data(cardText.utf8))
        return "{\"request_id\":\"\(card.requestID)\",\"sender_id\":\"\(sender)\",\"kind\":\"\(card.kind.rawValue)\","
            + "\"created_at\":\(card.createdAt),\"expires_at\":\(card.expiresAt),\"state\":\"pending\"}"
    }

    /// Stores a pending record for `cardText` and returns its item, as `Inbox` would have.
    func item(_ cardText: String) throws -> InboxItem {
        let bytes = Data(cardText.utf8)
        let card = try Card.parse(bytes)
        let record = CardRecord(
            hub: hub, inboxID: inboxID, senderID: senderID, requestID: card.requestID, cardBytes: bytes,
            state: .pending, pendingAnswer: nil, receivedAt: t0, expiresAt: card.expiresAt, blockedReason: nil)
        try archive.put(record)
        return InboxItem(id: card.requestID, record: record, card: card, senderName: "studio mac")
    }

    func record(_ cardText: String) throws -> CardRecord {
        let card = try Card.parse(Data(cardText.utf8))
        return try #require(try archive.record(hub: hub, inboxID: inboxID, requestID: card.requestID))
    }

    func opened(_ cardText: String) throws -> OpenedCard {
        let bytes = Data(cardText.utf8)
        return OpenedCard(card: try Card.parse(bytes), bytes: bytes, hash: sha256(bytes))
    }
}

/// A clock the tests move by sleeping, and a record of the sleeps.
private final class FakeTime: @unchecked Sendable {
    private let lock = NSLock()
    private var current: UInt64
    private var slept: [Double] = []
    let cancelOnSleep: Bool

    init(now: UInt64, cancelOnSleep: Bool = false) {
        current = now
        self.cancelOnSleep = cancelOnSleep
    }

    var sleeps: [Double] {
        lock.lock()
        defer { lock.unlock() }
        return slept
    }

    var now: UInt64 {
        lock.lock()
        defer { lock.unlock() }
        return current
    }

    var timing: Timing {
        Timing(
            now: { self.now },
            sleep: { seconds in
                if self.cancelOnSleep { throw CancellationError() }
                self.advance(seconds)
            })
    }

    private func advance(_ seconds: Double) {
        lock.lock()
        slept.append(seconds)
        current += UInt64(seconds)
        lock.unlock()
    }
}

/// Counts every signature made by either signing key, and makes each one take a moment so that two callers
/// that were not kept apart would both be inside `sign` at once. The delay blocks one pool thread for 150 ms, which
/// cannot deadlock the test: the other caller is on another thread, or (behind the gate) suspended, not blocked.
private final class SignatureCounter: @unchecked Sendable {
    private let lock = NSLock()
    private var total = 0
    var count: Int {
        lock.lock()
        defer { lock.unlock() }
        return total
    }
    func add() {
        lock.lock()
        total += 1
        lock.unlock()
    }
}

private struct CountingSigner: MessageSigner {
    let real: MessageSigner
    let counter: SignatureCounter
    var publicKey: SigningPublicKey { real.publicKey }
    func sign(_ message: Data) throws -> Signature {
        counter.add()
        Thread.sleep(forTimeInterval: 0.15)
        return try real.sign(message)
    }
}

private struct CountingKeyFactory: KeyFactory {
    let counter: SignatureCounter
    func create() throws -> (KeySet, handles: Data) { throw StorageError.secureEnclaveUnavailable }
    func restore(handles: Data) throws -> KeySet {
        let real = try SoftwareKeyFactory().restore(handles: handles)
        return KeySet(
            sig: CountingSigner(real: real.sig, counter: counter),
            sigStrict: CountingSigner(real: real.sigStrict, counter: counter), kem: real.kem)
    }
    func restoreDecryptor(handles: Data) throws -> CardDecryptor {
        try SoftwareKeyFactory().restoreDecryptor(handles: handles)
    }
}

private func answering(_ f: Fixture, _ time: FakeTime) throws -> Answering {
    Answering(context: try f.context(), timing: time.timing)
}

private let decided = Reply.json(200, "{\"state\":\"decided\"}")
private func decisionPosts() -> [Recorded] { StubProtocol.recorded.filter { $0.url.hasSuffix("/decision") } }
private func wire(_ call: Recorded) throws -> DecisionWire { try DecisionWire.parse(call.body) }

extension StubbedNetwork {
    @Suite struct AnsweringTests {
        // MARK: What is signed, and with which key

        @Test func biometric_cards_use_the_strict_key() async throws {
            for (action, approves) in [("approve", true), ("deny", false)] {
                let f = try Fixture()
                let item = try f.item(biometricCard)
                StubProtocol.script([decided])
                let outcome = await (try answering(f, FakeTime(now: t0 + 5))).answer(item, action: action, now: t0 + 5)
                #expect(outcome == .sent)

                let posts = decisionPosts()
                #expect(posts.count == 1)
                let sent = try wire(try #require(posts.first))
                #expect(sent.key == .strict)
                #expect(sent.actionID == action)
                #expect(sent.decidedAt == t0 + 5)

                // The signature verifies with the strict public key, and not with the standard one.
                let card = try f.opened(biometricCard)
                let message = decisionMessage(
                    inboxID: inboxID, senderID: senderID, card: card, actionID: action, decidedAt: t0 + 5)
                let signature = try Signature(raw: try Base64URL.decode(sent.sigD))
                #expect(f.keySet.sigStrict.publicKey.isValid(signature, for: message))
                #expect(!f.keySet.sig.publicKey.isValid(signature, for: message))
                #expect(
                    try verifyDecision(
                        device: f.keySet.publicKeys, inboxID: inboxID, senderID: senderID, card: card, wire: sent)
                        == approves)
                #expect(try f.record(biometricCard).state == (approves ? .approved : .denied))
                #expect(try f.record(biometricCard).pendingAnswer == nil)
            }
        }

        @Test func unlock_cards_use_the_standard_key() async throws {
            let f = try Fixture()
            let item = try f.item(unlockCard)
            StubProtocol.script([decided])
            #expect(await (try answering(f, FakeTime(now: t0 + 5))).answer(item, action: "approve", now: t0 + 5) == .sent)
            let sent = try wire(try #require(decisionPosts().first))
            #expect(sent.key == .std)
            let message = decisionMessage(
                inboxID: inboxID, senderID: senderID, card: try f.opened(unlockCard), actionID: "approve",
                decidedAt: t0 + 5)
            let signature = try Signature(raw: try Base64URL.decode(sent.sigD))
            #expect(f.keySet.sig.publicKey.isValid(signature, for: message))
            #expect(!f.keySet.sigStrict.publicKey.isValid(signature, for: message))
        }

        @Test func the_posted_request_names_the_inbox_the_request_and_the_token() async throws {
            let f = try Fixture()
            let item = try f.item(unlockCard)
            StubProtocol.script([decided])
            _ = await (try answering(f, FakeTime(now: t0 + 5))).answer(item, action: "deny", now: t0 + 5)
            let post = try #require(decisionPosts().first)
            #expect(post.method == "POST")
            #expect(post.url == "\(hub)/v1/inboxes/\(inboxID)/requests/AAECAwQFBgcICQoLDA0ODw/decision")
            #expect(post.header("Authorization") == "Bearer \(deviceToken)")
        }

        @Test func notices_and_unknown_actions_have_no_answer() async throws {
            let f = try Fixture()
            let notice = try f.item(noticeCard)
            let record = CardRecord(
                hub: hub, inboxID: inboxID, senderID: senderID, requestID: notice.record.requestID,
                cardBytes: Data(noticeCard.utf8), state: .notice, pendingAnswer: nil, receivedAt: t0,
                expiresAt: notice.record.expiresAt, blockedReason: nil)
            try f.archive.put(record)
            StubProtocol.script([])
            let answers = (try answering(f, FakeTime(now: t0 + 5)))
            #expect(await answers.answer(notice, action: "approve", now: t0 + 5) == .failed("not_answerable"))
            let item = try f.item(unlockCard)
            #expect(await answers.answer(item, action: "maybe", now: t0 + 5) == .failed("not_answerable"))
            #expect(StubProtocol.recorded.isEmpty)
            #expect(try f.record(unlockCard).state == .pending)
        }

        @Test func an_expired_card_is_not_signed() async throws {
            let f = try Fixture()
            let item = try f.item(unlockCard)
            StubProtocol.script([])
            #expect(await (try answering(f, FakeTime(now: t0 + 5))).answer(item, action: "approve", now: t0 + 301) == .expired)
            #expect(StubProtocol.recorded.isEmpty)
            let record = try f.record(unlockCard)
            #expect(record.state == .expired)
            #expect(record.pendingAnswer == nil)
        }

        // MARK: An answer is made once and survives

        @Test func answers_survive_a_relaunch() async throws {
            let f = try Fixture()
            let item = try f.item(unlockCard)
            // Offline; the first wait is cancelled, as when the app is killed.
            StubProtocol.script([.fail(.notConnectedToInternet)])
            let killed = FakeTime(now: t0 + 5, cancelOnSleep: true)
            #expect(await (try answering(f, killed)).answer(item, action: "approve", now: t0 + 5) == .failed("cancelled"))
            let firstWire = try #require(decisionPosts().first).body

            // The signed decision was stored before the first post and is still there.
            let stored = try f.record(unlockCard)
            #expect(stored.state == .answering)
            #expect(stored.pendingAnswer == firstWire)

            // A new Answering over the same stores posts the identical bytes, and does not sign again.
            StubProtocol.script([decided])
            let relaunched = FakeTime(now: t0 + 60)
            await (try answering(f, relaunched)).resumePending(now: t0 + 60)
            let posts = decisionPosts()
            #expect(posts.count == 1)
            #expect(try #require(posts.first).body == firstWire)
            let record = try f.record(unlockCard)
            #expect(record.state == .approved)
            #expect(record.pendingAnswer == nil)
        }

        @Test func a_damaged_record_file_blanks_nothing_and_stops_nothing() async throws {
            let f = try Fixture()
            let item = try f.item(unlockCard)
            StubProtocol.script([.fail(.notConnectedToInternet)])
            _ = await (try answering(f, FakeTime(now: t0 + 5, cancelOnSleep: true))).answer(
                item, action: "approve", now: t0 + 5)
            let other = CardRecord(
                hub: hub, inboxID: inboxID, senderID: senderID, requestID: "other-request", cardBytes: nil,
                state: .blocked, pendingAnswer: nil, receivedAt: t0, expiresAt: t0 + 300, blockedReason: "expired")
            try f.archive.put(other)
            let damaged = URL(fileURLWithPath: f.archive.directoryPathForTests).appendingPathComponent("damaged.json")
            try Data("{".utf8).write(to: damaged)

            // The hub is unreachable, so the list is exactly what the archive holds.
            StubProtocol.script([.fail(.notConnectedToInternet)])
            let items = await Inbox(context: try f.context()).refresh(now: t0 + 10)
            #expect(Set(items.map(\.record.requestID)) == [item.record.requestID, "other-request"])

            StubProtocol.script([decided])
            await (try answering(f, FakeTime(now: t0 + 60))).resumePending(now: t0 + 60)
            #expect(decisionPosts().count == 1)
            #expect(try f.record(unlockCard).state == .approved)
            #expect(FileManager.default.fileExists(atPath: damaged.path))
        }

        @Test func a_second_tap_posts_the_stored_decision() async throws {
            let f = try Fixture()
            let item = try f.item(unlockCard)
            StubProtocol.script([.fail(.notConnectedToInternet)])
            _ = await (try answering(f, FakeTime(now: t0 + 5, cancelOnSleep: true))).answer(
                item, action: "approve", now: t0 + 5)
            let firstWire = try #require(decisionPosts().first).body
            StubProtocol.script([decided])
            // The person taps the same button again, later: the stored decision goes out, unchanged.
            let outcome = await (try answering(f, FakeTime(now: t0 + 90))).answer(item, action: "approve", now: t0 + 90)
            #expect(outcome == .sent)
            #expect(try #require(decisionPosts().first).body == firstWire)
            #expect(try f.record(unlockCard).state == .approved)
        }

        @Test func a_request_is_signed_exactly_once() async throws {
            // Two taps on the same button at once, on a biometric card (two Face ID prompts if both signed).
            let f = try Fixture()
            let item = try f.item(biometricCard)
            let counter = SignatureCounter()
            StubProtocol.script([decided, decided])
            let first = Answering(context: try f.context(keys: CountingKeyFactory(counter: counter)), timing: FakeTime(now: t0 + 5).timing)
            async let a = first.answer(item, action: "approve", now: t0 + 5)
            async let b = first.answer(item, action: "approve", now: t0 + 5)
            #expect(await [a, b] == [.sent, .sent])
            #expect(counter.count == 1)
            #expect(Set(decisionPosts().map(\.body)).count == 1)

            // The same button, then the other one, one after the other.
            let g = try Fixture()
            let second = try g.item(unlockCard)
            let sequential = SignatureCounter()
            StubProtocol.script([.fail(.notConnectedToInternet)])
            let answers = Answering(
                context: try g.context(keys: CountingKeyFactory(counter: sequential)),
                timing: FakeTime(now: t0 + 5, cancelOnSleep: true).timing)
            _ = await answers.answer(second, action: "approve", now: t0 + 5)
            #expect(await answers.answer(second, action: "deny", now: t0 + 6) == .failed("answer_pending"))
            #expect(sequential.count == 1)

            // Both buttons at once.
            let h = try Fixture()
            let third = try h.item(unlockCard)
            let both = SignatureCounter()
            StubProtocol.script([decided, decided])
            let racing = Answering(context: try h.context(keys: CountingKeyFactory(counter: both)), timing: FakeTime(now: t0 + 5).timing)
            async let approve = racing.answer(third, action: "approve", now: t0 + 5)
            async let deny = racing.answer(third, action: "deny", now: t0 + 5)
            _ = await [approve, deny]
            #expect(both.count == 1)
        }

        @Test func a_tap_on_the_other_button_cannot_change_a_stored_answer() async throws {
            let f = try Fixture()
            let item = try f.item(unlockCard)
            StubProtocol.script([.fail(.notConnectedToInternet)])
            _ = await (try answering(f, FakeTime(now: t0 + 5, cancelOnSleep: true))).answer(
                item, action: "approve", now: t0 + 5)
            let firstWire = try #require(decisionPosts().first).body
            StubProtocol.script([])
            let outcome = await (try answering(f, FakeTime(now: t0 + 90))).answer(item, action: "deny", now: t0 + 90)
            #expect(outcome == .failed("answer_pending"))
            #expect(StubProtocol.recorded.isEmpty)  // nothing signed or posted
            let record = try f.record(unlockCard)
            #expect(record.state == .answering)
            #expect(record.pendingAnswer == firstWire)
        }

        @Test func concurrent_answers_sign_once() async throws {
            let f = try Fixture()
            let item = try f.item(biometricCard)
            StubProtocol.script([decided, decided, decided, decided])
            let answers = try answering(f, FakeTime(now: t0 + 5))
            let outcomes = await withTaskGroup(of: AnswerOutcome.self) { group in
                for _ in 0..<4 { group.addTask { await answers.answer(item, action: "approve", now: t0 + 5) } }
                var all: [AnswerOutcome] = []
                for await outcome in group { all.append(outcome) }
                return all
            }
            #expect(outcomes == Array(repeating: .sent, count: 4))
            let posts = decisionPosts()
            #expect(!posts.isEmpty)
            #expect(Set(posts.map(\.body)).count == 1)  // one signature, however often it was posted
            #expect(try f.record(biometricCard).state == .approved)

            // Two taps on different buttons at once: exactly one wins and only its decision is ever posted.
            let g = try Fixture()
            let second = try g.item(unlockCard)
            StubProtocol.script([decided, decided])
            let racing = try answering(g, FakeTime(now: t0 + 5))
            async let approve = racing.answer(second, action: "approve", now: t0 + 5)
            async let deny = racing.answer(second, action: "deny", now: t0 + 5)
            let pair = await [approve, deny]
            #expect(pair.filter { $0 == .sent }.count == 1)
            #expect(pair.filter { $0 == .failed("answer_pending") }.count == 1)
            #expect(Set(decisionPosts().map(\.body)).count == 1)
        }

        @Test func resuming_skips_expired_cards() async throws {
            let f = try Fixture()
            let item = try f.item(unlockCard)
            StubProtocol.script([.fail(.notConnectedToInternet)])
            _ = await (try answering(f, FakeTime(now: t0 + 5, cancelOnSleep: true))).answer(
                item, action: "approve", now: t0 + 5)
            StubProtocol.script([])
            await (try answering(f, FakeTime(now: t0 + 5))).resumePending(now: t0 + 301)
            #expect(StubProtocol.recorded.isEmpty)
            let record = try f.record(unlockCard)
            #expect(record.state == .expired)
            #expect(record.pendingAnswer == nil)
        }

        @Test func answers_retry_until_expiry() async throws {
            // Two 503s, then success: waits of 1 and 2 seconds.
            let f = try Fixture()
            let item = try f.item(unlockCard)
            StubProtocol.script([
                .json(503, "{\"error\":\"unavailable\"}"), .json(503, "{\"error\":\"unavailable\"}"), decided,
            ])
            let time = FakeTime(now: t0 + 5)
            #expect(await (try answering(f, time)).answer(item, action: "approve", now: t0 + 5) == .sent)
            #expect(time.sleeps == [1, 2])
            let posts = decisionPosts()
            #expect(posts.count == 3)
            #expect(Set(posts.map(\.body)).count == 1)  // the same bytes each time
            #expect(try f.record(unlockCard).state == .approved)

            // Offline until the card expires: 1, 2, 4, 8, then every 15 seconds, then failed.
            let g = try Fixture()
            let second = try g.item(unlockCard)
            StubProtocol.script(Array(repeating: .fail(.notConnectedToInternet), count: 60))
            let offline = FakeTime(now: t0 + 5)
            // The card ran out with the answer still unsent: a distinct outcome, and the stored answer is gone.
            #expect(await (try answering(g, offline)).answer(second, action: "approve", now: t0 + 5) == .expiredUnsent)
            #expect(Array(offline.sleeps.prefix(7)) == [1, 2, 4, 8, 15, 15, 15])
            #expect(Set(offline.sleeps.dropFirst(4)) == [15])
            #expect(offline.now > t0 + 300)
            #expect(offline.now <= t0 + 300 + 15)
            let record = try g.record(unlockCard)
            #expect(record.state == .expired)
            #expect(record.pendingAnswer == nil)
        }

        @Test func throttling_and_server_errors_retry_and_other_errors_stop() async throws {
            let f = try Fixture()
            let item = try f.item(unlockCard)
            StubProtocol.script([.json(429, "{\"error\":\"rate_limited\"}", headers: ["Retry-After": "20"]), decided])
            let time = FakeTime(now: t0 + 5)
            #expect(await (try answering(f, time)).answer(item, action: "approve", now: t0 + 5) == .sent)
            #expect(time.sleeps == [20])

            let g = try Fixture()
            let second = try g.item(unlockCard)
            StubProtocol.script([.json(400, "{\"error\":\"invalid_decision\"}")])
            let stopped = FakeTime(now: t0 + 5)
            #expect(
                await (try answering(g, stopped)).answer(second, action: "approve", now: t0 + 5)
                    == .failed("invalid_decision"))
            #expect(stopped.sleeps.isEmpty)
            #expect(try g.record(unlockCard).state == .answering)
        }

        @Test func late_answers_report_the_state() async throws {
            // 409 already_decided: the hub kept another decision.
            var f = try Fixture()
            var item = try f.item(unlockCard)
            StubProtocol.script([.json(409, "{\"error\":\"already_decided\"}")])
            #expect(await (try answering(f, FakeTime(now: t0 + 5))).answer(item, action: "approve", now: t0 + 5) == .alreadyDecided)
            #expect(try f.record(unlockCard).state == .answeredElsewhere)
            #expect(try f.record(unlockCard).pendingAnswer == nil)

            // 409 cancelled: H9 says why.
            for (reason, state) in [("answered_elsewhere", CardState.answeredElsewhere), ("withdrawn", .withdrawn)] {
                f = try Fixture()
                item = try f.item(unlockCard)
                StubProtocol.script([
                    .json(409, "{\"error\":\"cancelled\"}"),
                    .json(200, try f.stored(unlockCard, state: "cancelled", reason: reason)),
                ])
                #expect(await (try answering(f, FakeTime(now: t0 + 5))).answer(item, action: "approve", now: t0 + 5) == .cancelled)
                #expect(try f.record(unlockCard).state == state)
                #expect(StubProtocol.recorded.last?.method == "GET")
            }

            // 409 expired.
            f = try Fixture()
            item = try f.item(unlockCard)
            StubProtocol.script([.json(409, "{\"error\":\"expired\"}")])
            #expect(await (try answering(f, FakeTime(now: t0 + 5))).answer(item, action: "approve", now: t0 + 5) == .expired)
            #expect(try f.record(unlockCard).state == .expired)
            #expect(try f.record(unlockCard).pendingAnswer == nil)
        }

        @Test func a_second_tap_after_the_answer_reports_it() async throws {
            let f = try Fixture()
            let item = try f.item(unlockCard)
            StubProtocol.script([decided])
            let answers = (try answering(f, FakeTime(now: t0 + 5)))
            #expect(await answers.answer(item, action: "approve", now: t0 + 5) == .sent)
            StubProtocol.script([])
            #expect(await answers.answer(item, action: "approve", now: t0 + 6) == .sent)
            #expect(await answers.answer(item, action: "deny", now: t0 + 6) == .alreadyDecided)
            #expect(StubProtocol.recorded.isEmpty)
        }

        // MARK: Inbox

        @Test func unknown_senders_are_blocked() async throws {
            let f = try Fixture()
            StubProtocol.script([.json(200, "{\"requests\":[\(try f.meta(unlockCard, sender: strangerID))]}")])
            let items = await Inbox(context: try f.context()).refresh(now: t0 + 10)
            #expect(StubProtocol.recorded.map { "\($0.method) \($0.url)" } == ["GET \(hub)/v1/inboxes/\(inboxID)/requests"])
            let item = try #require(items.first)
            #expect(items.count == 1)
            #expect(item.record.state == .blocked)
            #expect(item.record.blockedReason == "unknown_sender")
            #expect(item.record.cardBytes == nil)
            #expect(item.record.senderID == strangerID)
            #expect(item.record.expiresAt == t0 + 10)  // never the hub's unverified expires_at
            #expect(item.card == nil)
            #expect(try f.archive.all().count == 1)

            // Blocked once, not fetched again.
            StubProtocol.script([.json(200, "{\"requests\":[\(try f.meta(unlockCard, sender: strangerID))]}")])
            _ = await Inbox(context: try f.context()).refresh(now: t0 + 20)
            #expect(StubProtocol.recorded.count == 1)

            // Seven days after the block, it is purged.
            StubProtocol.script([.json(200, "{\"requests\":[]}")])
            #expect(await Inbox(context: try f.context()).refresh(now: t0 + 10 + 604_801).isEmpty)
        }

        @Test func stored_lists_the_archive_without_asking_any_hub() async throws {
            let f = try Fixture()
            // The notification service extension stored this request; no refresh has run yet.
            let pushed = try f.item(unlockCard)
            StubProtocol.script([])
            let items = await Inbox(context: try f.context()).stored()
            #expect(StubProtocol.recorded.isEmpty)
            #expect(items.map(\.id) == [pushed.record.itemID])
            #expect(items.first?.card?.title == "Deploy café-api to production")
            #expect(items.first?.senderName == "studio mac")
            #expect(items.first?.record.state == .pending)
        }

        @Test func new_requests_are_opened_and_listed_pending_first() async throws {
            let f = try Fixture()
            // An older, answered card is already in the archive.
            let old = CardRecord(
                hub: hub, inboxID: inboxID, senderID: senderID, requestID: "ICEiIyQlJicoKSorLC0uLw",
                cardBytes: Data(noticeCard.utf8), state: .notice, pendingAnswer: nil, receivedAt: t0 - 100,
                expiresAt: t0 + 86_400, blockedReason: nil)
            try f.archive.put(old)
            StubProtocol.script([
                .json(200, "{\"requests\":[\(try f.meta(unlockCard))]}"),
                .json(200, try f.stored(unlockCard)),
            ])
            let items = await Inbox(context: try f.context()).refresh(now: t0 + 10)
            #expect(StubProtocol.recorded.map { "\($0.method) \($0.url)" } == [
                "GET \(hub)/v1/inboxes/\(inboxID)/requests",
                "GET \(hub)/v1/inboxes/\(inboxID)/requests/AAECAwQFBgcICQoLDA0ODw",
            ])
            #expect(StubProtocol.recorded.allSatisfy { $0.header("Authorization") == "Bearer \(deviceToken)" })
            #expect(items.map(\.record.requestID) == ["AAECAwQFBgcICQoLDA0ODw", "ICEiIyQlJicoKSorLC0uLw"])
            let first = try #require(items.first)
            #expect(first.id == "\(hub)/\(inboxID)/AAECAwQFBgcICQoLDA0ODw")
            #expect(first.record.state == .pending)
            #expect(first.record.cardBytes == Data(unlockCard.utf8))
            #expect(first.record.receivedAt == t0 + 10)
            #expect(first.record.expiresAt == t0 + 300)
            #expect(first.card?.title == "Deploy café-api to production")
            #expect(first.senderName == "studio mac")
        }

        @Test func a_card_that_fails_a_check_is_blocked_without_content() async throws {
            let f = try Fixture()
            // Sealed to the right inbox and sender but signed by a key this phone never paired.
            let intruder = try Fixture()
            let wrongKey = try intruder.seal(unlockCard)
            let card = try Card.parse(Data(unlockCard.utf8))
            let forged =
                "{\"request_id\":\"\(card.requestID)\",\"sender_id\":\"\(senderID)\",\"kind\":\"approval\","
                + "\"created_at\":\(card.createdAt),\"expires_at\":\(card.expiresAt),\"state\":\"pending\","
                + "\"enc\":\"\(Base64URL.encode(wrongKey.enc))\",\"ct\":\"\(Base64URL.encode(wrongKey.ct))\"}"
            StubProtocol.script([.json(200, "{\"requests\":[\(try f.meta(unlockCard))]}"), .json(200, forged)])
            let items = await Inbox(context: try f.context()).refresh(now: t0 + 10)
            let item = try #require(items.first)
            #expect(item.record.state == .blocked)
            #expect(item.record.blockedReason == "decrypt_failed")
            #expect(item.record.cardBytes == nil)
            #expect(item.record.expiresAt == t0 + 10)
            #expect(item.card == nil)
        }

        @Test func refresh_maps_what_the_hub_says_about_records_it_no_longer_lists() async throws {
            let f = try Fixture()
            let item = try f.item(unlockCard)  // pending
            // The hub lists nothing; H9 says another device decided.
            StubProtocol.script([
                .json(200, "{\"requests\":[]}"), .json(200, try f.stored(unlockCard, state: "decided")),
            ])
            _ = await Inbox(context: try f.context()).refresh(now: t0 + 10)
            #expect(try f.record(unlockCard).state == .answeredElsewhere)
            _ = item

            // Cancelled by the sender, by each reason.
            for (reason, state) in [("answered_elsewhere", CardState.answeredElsewhere), ("withdrawn", .withdrawn)] {
                let g = try Fixture()
                _ = try g.item(unlockCard)
                StubProtocol.script([
                    .json(200, "{\"requests\":[]}"),
                    .json(200, try g.stored(unlockCard, state: "cancelled", reason: reason)),
                ])
                _ = await Inbox(context: try g.context()).refresh(now: t0 + 10)
                #expect(try g.record(unlockCard).state == state)
            }

            // Derived expiry: nothing is reachable and the card is past its expiry.
            let h = try Fixture()
            _ = try h.item(unlockCard)
            StubProtocol.script([.fail(.notConnectedToInternet)])
            let items = await Inbox(context: try h.context()).refresh(now: t0 + 301)
            #expect(items.first?.record.state == .expired)
            #expect(try h.record(unlockCard).state == .expired)

            // A request the hub forgot (the sender was removed) is withdrawn.
            let j = try Fixture()
            _ = try j.item(unlockCard)
            StubProtocol.script([.json(200, "{\"requests\":[]}"), .json(404, "{\"error\":\"not_found\"}")])
            _ = await Inbox(context: try j.context()).refresh(now: t0 + 10)
            #expect(try j.record(unlockCard).state == .withdrawn)
        }

        @Test func a_decision_equal_to_ours_settles_as_our_answer_and_a_different_one_does_not() async throws {
            let f = try Fixture()
            let item = try f.item(unlockCard)
            StubProtocol.script([.fail(.notConnectedToInternet)])
            _ = await (try answering(f, FakeTime(now: t0 + 5, cancelOnSleep: true))).answer(
                item, action: "deny", now: t0 + 5)
            let ours = try #require(try f.record(unlockCard).pendingAnswer)
            let json = try #require(String(data: ours, encoding: .utf8))
            StubProtocol.script([
                .json(200, "{\"requests\":[]}"),
                .json(200, try f.stored(unlockCard, state: "decided").dropLast() + ",\"decision\":\(json)}"),
            ])
            _ = await Inbox(context: try f.context()).refresh(now: t0 + 10)
            #expect(try f.record(unlockCard).state == .denied)

            let g = try Fixture()
            let second = try g.item(unlockCard)
            StubProtocol.script([.fail(.notConnectedToInternet)])
            _ = await (try answering(g, FakeTime(now: t0 + 5, cancelOnSleep: true))).answer(
                second, action: "deny", now: t0 + 5)
            let other = "{\"action_id\":\"approve\",\"decided_at\":\(t0 + 6),\"key\":\"std\",\"sig_d\":\"\(Base64URL.encode(Data(repeating: 1, count: 64)))\"}"
            StubProtocol.script([
                .json(200, "{\"requests\":[]}"),
                .json(200, try g.stored(unlockCard, state: "decided").dropLast() + ",\"decision\":\(other)}"),
            ])
            _ = await Inbox(context: try g.context()).refresh(now: t0 + 10)
            #expect(try g.record(unlockCard).state == .answeredElsewhere)
            #expect(try g.record(unlockCard).pendingAnswer == nil)
        }

        @Test func an_ingest_racing_an_answer_leaves_the_answering_record_alone() async throws {
            let f = try Fixture()
            let card = try Card.parse(Data(unlockCard.utf8))
            let answeringRecord = CardRecord(
                hub: hub, inboxID: inboxID, senderID: senderID, requestID: card.requestID,
                cardBytes: Data(unlockCard.utf8), state: .answering, pendingAnswer: Data("{\"stored\":1}".utf8),
                receivedAt: t0, expiresAt: card.expiresAt, blockedReason: nil)
            let archive = f.archive
            // The refresh saw no record, then, while it fetched the envelope, the answer created and signed one.
            StubProtocol.script(
                [
                    .json(200, "{\"requests\":[\(try f.meta(unlockCard))]}"),
                    .json(200, try f.stored(unlockCard)),
                ],
                onRequest: { call in
                    if call.url.hasSuffix(card.requestID) { _ = try? archive.create(answeringRecord) }
                })
            let items = await Inbox(context: try f.context()).refresh(now: t0 + 10)
            #expect(try f.record(unlockCard) == answeringRecord)
            #expect(items.first?.record.state == .answering)
            #expect(try f.archive.all().count == 1)
        }

        // MARK: Senders and hubs

        @Test func removing_a_sender_tells_the_hub_then_forgets_it() async throws {
            let f = try Fixture()
            _ = try f.item(unlockCard)
            StubProtocol.script([.response(204)])
            let sender = try #require(try f.state.load().senders.first)
            try await (try answering(f, FakeTime(now: t0 + 5))).removeSender(sender)
            let call = try #require(StubProtocol.recorded.first)
            #expect(call.method == "DELETE")
            #expect(call.url == "\(hub)/v1/inboxes/\(inboxID)/senders/\(senderID)")
            #expect(call.header("Authorization") == "Bearer \(deviceToken)")
            #expect(try f.state.load().senders.isEmpty)
            #expect(try f.record(unlockCard).state == .withdrawn)

            // A network failure changes nothing.
            let g = try Fixture()
            StubProtocol.script([.fail(.notConnectedToInternet)])
            await #expect(throws: NetError.unreachable("network error -1009")) {
                try await (try answering(g, FakeTime(now: t0 + 5))).removeSender(try #require(try g.state.load().senders.first))
            }
            #expect(try g.state.load().senders.count == 1)
        }

        @Test func leaving_one_of_two_hubs_keeps_the_relay_registration() async throws {
            let f = try Fixture()
            let other = "https://hub2.example.com"
            let otherInbox = Base64URL.encode(Data(repeating: 6, count: 16))
            var state = try f.state.load()
            state.hubs.append(HubRecord(hub: other, inboxID: otherInbox, capID: String(repeating: "cd", count: 32)))
            try f.state.save(state)
            try f.secrets.write(SecretName.relayApns, Data("marker".utf8))
            StubProtocol.script([.response(204), .response(204)])
            try await (try answering(f, FakeTime(now: t0 + 5))).leaveHub(try #require(state.hubs.first))
            #expect(StubProtocol.recorded.map { "\($0.method) \($0.url)" } == [
                "DELETE \(hub)/v1/inboxes/\(inboxID)", "DELETE \(relayURL)/v1/caps/\(capID)",
            ])
            #expect(try f.state.load().hubs.map(\.hub) == [other])
            #expect(try f.secrets.read(SecretName.relaySecret) == Data(relaySecret.utf8))
            #expect(try f.secrets.read(SecretName.relayApns) == Data("marker".utf8))
        }

        @Test func a_relay_that_already_forgot_the_phone_still_lets_the_last_hub_go() async throws {
            let f = try Fixture()
            try f.secrets.write(SecretName.relayApns, Data("marker".utf8))
            StubProtocol.script([.response(204), .json(401, "{\"error\":\"unauthorized\"}")])
            try await (try answering(f, FakeTime(now: t0 + 5))).leaveHub(try #require(try f.state.load().hubs.first))
            #expect(try f.state.load().hubs.isEmpty)
            #expect(try f.secrets.read(SecretName.relaySecret) == nil)
            #expect(try f.secrets.read(SecretName.relayApns) == nil)
        }

        @Test func leaving_the_last_hub_offline_still_leaves() async throws {
            let f = try Fixture()
            try f.secrets.write(SecretName.relayApns, Data("marker".utf8))
            StubProtocol.script([.response(204), .fail(.notConnectedToInternet)])
            try await (try answering(f, FakeTime(now: t0 + 5))).leaveHub(try #require(try f.state.load().hubs.first))
            #expect(StubProtocol.recorded.count == 2)
            #expect(try f.state.load().hubs.isEmpty)
            #expect(try f.secrets.read(SecretName.hubToken(hub)) == nil)
            // The relay could not be told: the registration stays for a later cleanup or a later pairing.
            #expect(try f.secrets.read(SecretName.relaySecret) == Data(relaySecret.utf8))
            #expect(try f.secrets.read(SecretName.relayApns) == Data("marker".utf8))
        }

        @Test func leaving_a_hub_forgets_everything_about_it() async throws {
            let f = try Fixture()
            _ = try f.item(unlockCard)
            StubProtocol.script([.response(204), .response(204)])
            let record = try #require(try f.state.load().hubs.first)
            try await (try answering(f, FakeTime(now: t0 + 5))).leaveHub(record)
            // The last hub: the relay registration goes, which revokes the capability with it.
            #expect(StubProtocol.recorded.map { "\($0.method) \($0.url)" } == [
                "DELETE \(hub)/v1/inboxes/\(inboxID)", "DELETE \(relayURL)/v1/devices",
            ])
            #expect(StubProtocol.recorded[0].header("Authorization") == "Bearer \(deviceToken)")
            #expect(StubProtocol.recorded[1].header("Authorization") == "Bearer \(relaySecret)")
            #expect(try f.secrets.read(SecretName.relaySecret) == nil)
            #expect(try f.secrets.read(SecretName.relayApns) == nil)
            let state = try f.state.load()
            #expect(state.hubs.isEmpty)
            #expect(state.senders.isEmpty)
            #expect(try f.secrets.read(SecretName.hubToken(hub)) == nil)
            #expect(try f.secrets.read(SecretName.hubKeys(hub)) == nil)
            #expect(try f.archive.all().isEmpty)

            // A hub that already forgot this phone is fine; a dead network keeps everything.
            let g = try Fixture()
            StubProtocol.script([.json(401, "{\"error\":\"unauthorized\"}"), .json(404, "{\"error\":\"not_found\"}")])
            try await (try answering(g, FakeTime(now: t0 + 5))).leaveHub(try #require(try g.state.load().hubs.first))
            #expect(try g.state.load().hubs.isEmpty)
            let h = try Fixture()
            StubProtocol.script([.fail(.notConnectedToInternet)])
            await #expect(throws: NetError.unreachable("network error -1009")) {
                try await (try answering(h, FakeTime(now: t0 + 5))).leaveHub(try #require(try h.state.load().hubs.first))
            }
            #expect(try h.state.load().hubs.count == 1)
            #expect(try h.secrets.read(SecretName.hubToken(hub)) != nil)
        }
    }
}
