import CryptoKit
import Foundation
import RipcordCore
import Testing

@testable import RipcordKit

private let hub = "https://hub.example.com"
private let t0: UInt64 = 1_795_581_172
private let deviceToken = Base64URL.encode(Data(repeating: 12, count: 32))
private let blockedTitle = "Ripcord blocked an unverified request"

private func hexBytes(_ text: String) -> Data {
    var data = Data()
    var index = text.startIndex
    while index < text.endIndex {
        let next = text.index(index, offsetBy: 2)
        data.append(UInt8(text[index..<next], radix: 16)!)
        index = next
    }
    return data
}

private func vectorFile(_ name: String) throws -> Data {
    let url = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent()  // RipcordKitTests
        .appendingPathComponent("../../../../protocol/vectors/\(name)")
        .standardizedFileURL
    return try Data(contentsOf: url)
}

private func vectors() throws -> [String: Any] {
    try #require(JSONSerialization.jsonObject(with: vectorFile("hpke-envelope.json")) as? [String: Any])
}

private func number(_ value: Any?) -> UInt64 { (value as! NSNumber).uint64Value }

/// A key factory that records which restore was asked for, and refuses to load the signing keys.
private final class SpyKeyFactory: KeyFactory, @unchecked Sendable {
    private let lock = NSLock()
    private var names: [String] = []
    var calls: [String] { lock.withLock { names } }

    func create() throws -> (KeySet, handles: Data) { try SoftwareKeyFactory().create() }
    func restore(handles: Data) throws -> KeySet {
        lock.withLock { names.append("restore") }
        throw StorageError.secureEnclaveUnavailable
    }
    func restoreDecryptor(handles: Data) throws -> CardDecryptor {
        lock.withLock { names.append("restoreDecryptor") }
        return try SoftwareKeyFactory().restoreDecryptor(handles: handles)
    }
}

/// A phone paired with the hub of protocol/vectors/hpke-envelope.json: its recipient key, its sender key,
/// inbox `inbox-1`, sender `sender-1`, and a second paired sender `sender-2` with an unrelated key.
private struct Fixture {
    let secrets = MemorySecretStore()
    let state: StateStore
    let archive: CardArchive
    let root: [String: Any]

    init(hubs: [HubRecord]? = nil) throws {
        root = try vectors()
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(
            "ripcord-notify-\(UUID().uuidString)")
        state = StateStore(directory: directory.appendingPathComponent("state"))
        archive = CardArchive(directory: directory.appendingPathComponent("cards"))
        let handles = msg([
            .string("ripcord-keys-v1"), .string("software"), .bytes(SoftwareSigner().raw),
            .bytes(SoftwareSigner().raw), .bytes(hexBytes(root["recipient_kem_sk"] as! String)),
        ])
        try secrets.write(SecretName.hubKeys(hub), handles)
        try secrets.write(SecretName.hubToken(hub), Data(deviceToken.utf8))
        try state.save(
            AppState(
                deviceName: "Test iPhone", hubs: hubs ?? [HubRecord(hub: hub, inboxID: "inbox-1", capID: "cap-1")],
                senders: [
                    SenderRecord(
                        hub: hub, inboxID: "inbox-1", senderID: "sender-1", name: "studio mac",
                        spk: hexBytes(root["sender_sig_pub"] as! String), pairedAt: t0),
                    SenderRecord(
                        hub: hub, inboxID: "inbox-1", senderID: "sender-2", name: "other sender",
                        spk: P256.Signing.PrivateKey().publicKey.x963Representation, pairedAt: t0),
                ]))
    }

    var opener: NotificationOpener {
        NotificationOpener(
            context: PhoneContext(
                secrets: secrets, state: state, archive: archive, keys: SoftwareKeyFactory(),
                relay: try! RelayClient(url: "https://relay.example.com", session: StubProtocol.session()),
                session: StubProtocol.session(), apnsToken: { nil }, apnsEnv: "sandbox"))
    }

    var valid: [String: Any] { root["valid"] as! [String: Any] }

    /// userInfo for a vector case, with `e` and `c` inline unless `inline` is false.
    func push(_ c: [String: Any], inline: Bool = true, hubURL: String = hub) -> [AnyHashable: Any] {
        var s: [String: Any] = [
            "h": hubURL, "i": c["inbox_id"]!, "s": c["sender_id"]!, "r": c["request_id"]!,
            "x": number(c["expires_at"]),
        ]
        if inline {
            s["e"] = Base64URL.encode(hexBytes(c["enc"] as! String))
            s["c"] = Base64URL.encode(hexBytes(c["ct"] as! String))
        }
        return ["aps": ["alert": "Ripcord: new request"], "s": s]
    }

    /// An H9 answer for the valid vector, with metadata overrides.
    func h9(requestID: String? = nil, senderID: String? = nil, expiresAt: UInt64? = nil) -> Reply {
        .json(200, h9Text(requestID: requestID, senderID: senderID, expiresAt: expiresAt))
    }

    func h9Text(requestID: String? = nil, senderID: String? = nil, expiresAt: UInt64? = nil) -> String {
        let v = valid
        let text =
            "{\"request_id\":\"\(requestID ?? (v["request_id"] as! String))\","
            + "\"sender_id\":\"\(senderID ?? (v["sender_id"] as! String))\",\"kind\":\"approval\","
            + "\"created_at\":\(t0),\"expires_at\":\(expiresAt ?? number(v["expires_at"])),\"state\":\"pending\","
            + "\"enc\":\"\(Base64URL.encode(hexBytes(v["enc"] as! String)))\","
            + "\"ct\":\"\(Base64URL.encode(hexBytes(v["ct"] as! String)))\"}"
        return text
    }

    func record(_ c: [String: Any]) throws -> CardRecord? {
        try archive.record(hub: hub, inboxID: c["inbox_id"] as! String, requestID: c["request_id"] as! String)
    }
}

private func expectBlocked(_ outcome: NotificationOutcome, reason: String? = nil) throws {
    guard case .blocked(let text, let why) = outcome else {
        Issue.record("expected blocked, got \(outcome)")
        return
    }
    #expect(text.title == blockedTitle)
    #expect(text.subtitle == "")
    #expect(text.body == "Open Ripcord to see why.")
    #expect(text.badge == nil)
    #expect(text.category == nil)
    #expect(text.threadID == "")
    #expect(!text.sound)
    if let reason { #expect(why == reason) }
}

extension StubbedNetwork {
    @Suite struct NotificationTests {
        @Test func vector_pushes_open() async throws {
            let f = try Fixture()
            let v = f.valid
            let now = number(v["now"])
            let outcome = await f.opener.open(f.push(v), now: now)
            guard case .card(let text, let record) = outcome else {
                Issue.record("expected card, got \(outcome)")
                return
            }
            #expect(text.title == "Deploy café-api to production")
            #expect(text.subtitle == "Warning · studio mac")
            #expect(text.body == "All the tests have run.\nAgent: Claude\nIn: ~/code/web/cafe-api")
            #expect(text.category == "RIPCORD_APPROVE_UNLOCK")
            #expect(text.threadID == "inbox-1")
            #expect(text.sound)
            #expect(record.state == .pending)
            #expect(record.cardBytes == Data((v["card"] as! String).utf8))
            #expect(record.expiresAt == 1_795_581_472)
            #expect(record.receivedAt == now)
            #expect(try f.record(v) == record)
        }

        @Test func the_opener_restores_only_the_decryptor() async throws {
            let f = try Fixture()
            let v = f.valid
            let spy = SpyKeyFactory()
            let opener = NotificationOpener(
                context: PhoneContext(
                    secrets: f.secrets, state: f.state, archive: f.archive, keys: spy,
                    relay: try RelayClient(url: "https://relay.example.com", session: StubProtocol.session()),
                    session: StubProtocol.session(), apnsToken: { nil }, apnsEnv: "sandbox"))
            let outcome = await opener.open(f.push(v), now: number(v["now"]))
            guard case .card = outcome else {
                Issue.record("expected card, got \(outcome)")
                return
            }
            #expect(spy.calls == ["restoreDecryptor"])
        }

        @Test func fetch_mode_pushes_open_with_a_ten_second_fetch() async throws {
            let f = try Fixture()
            let v = f.valid
            StubProtocol.script([f.h9()])
            let outcome = await f.opener.open(f.push(v, inline: false), now: number(v["now"]))
            guard case .card(let text, _) = outcome else {
                Issue.record("expected card, got \(outcome)")
                return
            }
            #expect(text.title == "Deploy café-api to production")
            let calls = StubProtocol.recorded
            #expect(calls.count == 1)
            #expect(calls.first?.timeout == 10)
            #expect(calls.first?.url == "https://hub.example.com/v1/inboxes/inbox-1/requests/AAECAwQFBgcICQoLDA0ODw")
        }

        @Test func an_existing_record_is_kept() async throws {
            let f = try Fixture()
            let v = f.valid
            let existing = CardRecord(
                hub: hub, inboxID: "inbox-1", senderID: "sender-1", requestID: v["request_id"] as! String,
                cardBytes: Data((v["card"] as! String).utf8), state: .approved, pendingAnswer: nil, receivedAt: 5,
                expiresAt: 1_795_581_472, blockedReason: nil)
            try f.archive.put(existing)
            let outcome = await f.opener.open(f.push(v), now: number(v["now"]))
            guard case .card(let text, let record) = outcome else {
                Issue.record("expected card, got \(outcome)")
                return
            }
            // The request is settled on this phone: the card's text, no actions and no sound.
            #expect(text.title == "Deploy café-api to production")
            #expect(text.category == nil)
            #expect(!text.sound)
            #expect(record == existing)
            #expect(try f.record(v) == existing)
        }

        private func existing(_ f: Fixture, state: CardState, blockedReason: String? = nil) throws -> CardRecord {
            let v = f.valid
            let record = CardRecord(
                hub: hub, inboxID: "inbox-1", senderID: "sender-1", requestID: v["request_id"] as! String,
                cardBytes: state == .blocked ? nil : Data((v["card"] as! String).utf8), state: state,
                pendingAnswer: nil, receivedAt: 5, expiresAt: 1_795_581_472, blockedReason: blockedReason)
            try f.archive.put(record)
            return record
        }

        @Test func a_request_already_blocked_on_this_phone_shows_the_blocked_text() async throws {
            let f = try Fixture()
            let stored = try existing(f, state: .blocked, blockedReason: "bad_signature")
            let outcome = await f.opener.open(f.push(f.valid), now: number(f.valid["now"]))
            try expectBlocked(outcome, reason: "bad_signature")
            #expect(try f.record(f.valid) == stored)
        }

        @Test func a_blocked_record_without_a_reason_is_named_blocked() async throws {
            let f = try Fixture()
            _ = try existing(f, state: .blocked)
            try expectBlocked(await f.opener.open(f.push(f.valid), now: number(f.valid["now"])), reason: "blocked")
        }

        @Test func a_settled_request_gets_no_actions_and_no_sound() async throws {
            for state in [CardState.answering, .approved, .denied, .answeredElsewhere, .withdrawn, .expired] {
                let f = try Fixture()
                let stored = try existing(f, state: state)
                let outcome = await f.opener.open(f.push(f.valid), now: number(f.valid["now"]))
                guard case .card(let text, let record) = outcome else {
                    Issue.record("expected card for \(state), got \(outcome)")
                    continue
                }
                #expect(text.title == "Deploy café-api to production", "\(state)")
                #expect(text.category == nil, "\(state)")
                #expect(!text.sound, "\(state)")
                #expect(record == stored, "\(state)")
            }
        }

        @Test func a_request_the_app_stored_as_pending_keeps_its_actions() async throws {
            let f = try Fixture()
            _ = try existing(f, state: .pending)
            let outcome = await f.opener.open(f.push(f.valid), now: number(f.valid["now"]))
            guard case .card(let text, _) = outcome else {
                Issue.record("expected card, got \(outcome)")
                return
            }
            #expect(text.category == "RIPCORD_APPROVE_UNLOCK")
            #expect(text.sound)
        }

        @Test func a_waiting_request_whose_expiry_has_come_gets_no_actions_and_no_sound() async throws {
            // At its last second the card still opens, but no answer could arrive in time.
            let last: UInt64 = 1_795_581_472
            let f = try Fixture()
            _ = try existing(f, state: .pending)
            guard case .card(let text, _) = await f.opener.open(f.push(f.valid), now: last) else {
                Issue.record("expected card")
                return
            }
            #expect(text.title == "Deploy café-api to production")
            #expect(text.category == nil)
            #expect(!text.sound)
            // A record whose own expiry has passed, the same.
            let g = try Fixture()
            var stored = try existing(g, state: .pending)
            stored.expiresAt = last - 60
            try g.archive.put(stored)
            guard case .card(let late, _) = await g.opener.open(g.push(g.valid), now: last - 30) else {
                Issue.record("expected card")
                return
            }
            #expect(late.category == nil)
            #expect(!late.sound)
            // One second earlier, a new request keeps them.
            let h = try Fixture()
            guard case .card(let fresh, _) = await h.opener.open(h.push(h.valid), now: last - 1) else {
                Issue.record("expected card")
                return
            }
            #expect(fresh.category == "RIPCORD_APPROVE_UNLOCK")
            #expect(fresh.sound)
        }

        @Test func only_the_six_answered_or_ended_states_count_as_settled() {
            // A notice has nothing to answer: its record keeps its category and its sound.
            for state in [CardState.answering, .approved, .denied, .answeredElsewhere, .withdrawn, .expired] {
                #expect(NotificationOpener.isSettled(state), "\(state)")
            }
            #expect(!NotificationOpener.isSettled(.pending))
            #expect(!NotificationOpener.isSettled(.notice))
        }

        @Test func notification_text_shows_hidden_characters() throws {
            let card = try Card.parse(Card.hiddenCharacterCard)
            #expect(NotificationOpener.title(card) == "Pay⟨U+202E⟩evil")
            #expect(NotificationOpener.body(card) == "line⟨U+200B⟩one\ntwo\nHo⟨U+0000⟩st: a⟨U+2028⟩b")
        }

        @Test func lying_pushes_are_blocked() async throws {
            let reasons: [String: String] = [
                "sender ID relabelled": "decrypt_failed",
                "inbox ID relabelled": "unknown_inbox",
                "expires_at changed by 60 in the metadata": "decrypt_failed",
                "request ID changed in the metadata": "decrypt_failed",
                "last ct byte flipped": "decrypt_failed",
                "enc taken from another seal": "decrypt_failed",
                "plaintext has one field": "malformed_frame",
                "card signed by an unpaired key": "bad_signature",
                "card request ID differs from the metadata": "envelope_mismatch",
                "opened one second after expiry": "expired",
            ]
            let cases = try #require(try vectors()["invalid"] as? [[String: Any]])
            #expect(cases.count == reasons.count)
            for c in cases {
                let f = try Fixture()
                let name = c["name"] as! String
                let now = number(c["now"])
                let outcome = await f.opener.open(f.push(c), now: now)
                try expectBlocked(outcome, reason: reasons[name])
                if reasons[name] == "unknown_inbox" {
                    #expect(try f.archive.all().isEmpty)
                    continue
                }
                let stored = try #require(try f.record(c), "\(name)")
                #expect(stored.state == .blocked, "\(name)")
                #expect(stored.cardBytes == nil)
                #expect(stored.blockedReason == reasons[name])
                #expect(stored.expiresAt == now)
                #expect(stored.receivedAt == now)
                #expect(stored.senderID == c["sender_id"] as? String)
            }
        }

        @Test func pushes_naming_another_paired_sender_are_blocked() async throws {
            let f = try Fixture()
            var v = f.valid
            v["sender_id"] = "sender-2"
            let outcome = await f.opener.open(f.push(v), now: number(v["now"]))
            try expectBlocked(outcome, reason: "decrypt_failed")
            #expect(try f.record(v)?.state == .blocked)
        }

        @Test func lying_fetch_mode_answers_are_blocked() async throws {
            let lies: [(String, (Fixture) -> Reply, String)] = [
                ("request_id", { $0.h9(requestID: "EBESExQVFhcYGRobHB0eHw") }, "envelope_mismatch"),
                ("sender_id", { $0.h9(senderID: "sender-2") }, "sender_mismatch"),
                ("expires_at", { $0.h9(expiresAt: 1_795_581_532) }, "envelope_mismatch"),
            ]
            for (name, reply, reason) in lies {
                let f = try Fixture()
                let v = f.valid
                StubProtocol.script([reply(f)])
                let outcome = await f.opener.open(f.push(v, inline: false), now: number(v["now"]))
                try expectBlocked(outcome, reason: reason)
                let stored = try #require(try f.record(v), "\(name)")
                #expect(stored.state == .blocked)
                #expect(stored.cardBytes == nil)
                #expect(stored.expiresAt == number(v["now"]))
            }
        }

        @Test func unreachable_hubs_block_fetch_mode_pushes() async throws {
            let f = try Fixture()
            let v = f.valid
            StubProtocol.script([.fail(.timedOut)])
            let outcome = await f.opener.open(f.push(v, inline: false), now: number(v["now"]))
            try expectBlocked(outcome, reason: "fetch_failed")
            #expect(try f.archive.all().isEmpty)
        }

        @Test func transient_failures_leave_the_request_for_the_next_refresh() async throws {
            for failure in [Reply.fail(.timedOut), .json(503, "{\"error\":\"unavailable\"}")] {
                let f = try Fixture()
                let v = f.valid
                let now = number(v["now"])
                StubProtocol.script([failure])
                try expectBlocked(await f.opener.open(f.push(v, inline: false), now: now), reason: "fetch_failed")
                #expect(try f.archive.all().isEmpty)

                StubProtocol.script([.json(200, "{\"requests\":[\(f.h9Text())]}"), f.h9()])
                let inbox = Inbox(context: f.opener.contextForTests, timing: Timing(now: { now }, sleep: { _ in }))
                let items = await inbox.refresh()
                #expect(items.count == 1)
                #expect(items.first?.record.state == .pending)
                #expect(items.first?.card?.title == "Deploy café-api to production")
                #expect(items.first?.card?.actions.map(\.id) == ["approve", "deny"])
            }
        }

        @Test func local_failures_write_no_record() async throws {
            let v = try Fixture().valid
            let now = number(v["now"])
            var f = try Fixture()
            try f.secrets.write(SecretName.hubKeys(hub), Data("junk".utf8))
            try expectBlocked(await f.opener.open(f.push(v), now: now), reason: "keys_unavailable")
            f = try Fixture()
            try f.secrets.delete(SecretName.hubToken(hub))
            try expectBlocked(await f.opener.open(f.push(v, inline: false), now: now), reason: "no_token")
            #expect(try f.archive.all().isEmpty)
        }

        @Test func verification_failures_keep_an_existing_record_untouched() async throws {
            let f = try Fixture()
            let v = f.valid
            let existing = CardRecord(
                hub: hub, inboxID: "inbox-1", senderID: "sender-1", requestID: v["request_id"] as! String,
                cardBytes: Data((v["card"] as! String).utf8), state: .pending, pendingAnswer: nil, receivedAt: 5,
                expiresAt: 1_795_581_472, blockedReason: nil)
            try f.archive.put(existing)
            let url = URL(fileURLWithPath: f.archive.directoryPathForTests)
            func snapshot() throws -> [String: Data] {
                try Dictionary(
                    uniqueKeysWithValues: FileManager.default.contentsOfDirectory(at: url, includingPropertiesForKeys: nil)
                        .map { ($0.lastPathComponent, try Data(contentsOf: $0)) })
            }
            let before = try snapshot()
            var lie = v
            lie["expires_at"] = number(v["expires_at"]) + 60
            try expectBlocked(await f.opener.open(f.push(lie), now: number(v["now"])), reason: "decrypt_failed")
            #expect(try snapshot() == before)
            #expect(try f.record(v) == existing)
        }

        @Test func unknown_inboxes_are_blocked() async throws {
            let v = try Fixture().valid
            // an unknown hub
            var f = try Fixture()
            try expectBlocked(
                await f.opener.open(f.push(v, hubURL: "https://other.example.com"), now: number(v["now"])),
                reason: "unknown_hub")
            #expect(try f.archive.all().isEmpty)
            // an unknown inbox on a known hub
            var other = v
            other["inbox_id"] = "inbox-9"
            try expectBlocked(await f.opener.open(f.push(other), now: number(v["now"])), reason: "unknown_inbox")
            #expect(try f.archive.all().isEmpty)
            // no hubs at all
            f = try Fixture(hubs: [])
            try expectBlocked(await f.opener.open(f.push(v), now: number(v["now"])), reason: "unknown_hub")
            #expect(try f.archive.all().isEmpty)
            // an unknown sender
            f = try Fixture()
            var stranger = v
            stranger["sender_id"] = "sender-9"
            try expectBlocked(await f.opener.open(f.push(stranger), now: number(v["now"])), reason: "unknown_sender")
            #expect(try f.record(stranger)?.state == .blocked)
        }

        @Test func unreadable_pushes_are_blocked_and_leave_no_record() async throws {
            let f = try Fixture()
            let v = f.valid
            var good = f.push(v)["s"] as! [String: Any]
            let now = number(v["now"])
            func bad(_ change: (inout [String: Any]) -> Void) async -> NotificationOutcome {
                var s = good
                change(&s)
                return await f.opener.open(["s": s], now: now)
            }
            try expectBlocked(await f.opener.open([:], now: now), reason: "bad_push")
            try expectBlocked(await f.opener.open(["s": "text"], now: now), reason: "bad_push")
            try expectBlocked(await bad { $0["h"] = "http://hub.example.com" }, reason: "bad_push")
            try expectBlocked(await bad { $0["i"] = "bad id" }, reason: "bad_push")
            try expectBlocked(await bad { $0["s"] = nil }, reason: "bad_push")
            try expectBlocked(await bad { $0["x"] = 1.5 }, reason: "bad_push")
            try expectBlocked(await bad { $0["x"] = true }, reason: "bad_push")
            try expectBlocked(await bad { $0["x"] = "1795581472" }, reason: "bad_push")
            try expectBlocked(await bad { $0["e"] = nil }, reason: "bad_push")
            try expectBlocked(await bad { $0["c"] = nil }, reason: "bad_push")
            try expectBlocked(await bad { $0["e"] = "not base64url!" }, reason: "bad_push")
            #expect(try f.archive.all().isEmpty)
            // unknown keys are ignored
            good["z"] = "extra"
            let outcome = await f.opener.open(["s": good], now: now)
            if case .card = outcome {} else { Issue.record("unknown keys must be ignored: \(outcome)") }
        }

        @Test func push_data_parses_the_spec_shape() throws {
            let f = try Fixture()
            let parsed = try PushData.parse(f.push(f.valid))
            #expect(parsed.hub == hub)
            #expect(parsed.inboxID == "inbox-1")
            #expect(parsed.senderID == "sender-1")
            #expect(parsed.requestID == "AAECAwQFBgcICQoLDA0ODw")
            #expect(parsed.expiresAt == 1_795_581_472)
            #expect(parsed.enc == hexBytes(f.valid["enc"] as! String))
            #expect(parsed.ct == hexBytes(f.valid["ct"] as! String))
            let fetch = try PushData.parse(f.push(f.valid, inline: false))
            #expect(fetch.enc == nil && fetch.ct == nil)
        }

        @Test func categories_match_spec() {
            let categories = NotificationOpener.categories
            #expect(categories.map(\.id) == ["RIPCORD_APPROVE_UNLOCK", "RIPCORD_APPROVE_BIOMETRIC", "RIPCORD_NOTICE"])
            func flat(_ id: String) -> [String] {
                categories.first { $0.id == id }!.actions.map { "\($0.id)|\($0.title)|\($0.options.joined(separator: ","))" }
            }
            #expect(
                flat("RIPCORD_APPROVE_UNLOCK") == [
                    "approve|Approve|authenticationRequired", "deny|Deny|authenticationRequired,destructive",
                ])
            #expect(
                flat("RIPCORD_APPROVE_BIOMETRIC") == ["review|Review|foreground", "deny|Deny|foreground,destructive"])
            #expect(flat("RIPCORD_NOTICE").isEmpty)
        }

        // MARK: Cards the vector file does not carry

        @Test func categories_severity_and_fields_follow_the_card() async throws {
            let cases: [(card: String, category: String, subtitle: String, body: String, state: CardState)] = [
                (
                    #"{"v":1,"kind":"approval","request_id":"EBESExQVFhcYGRobHB0eHw","title":"Delete branch","severity":"critical","actions":[{"id":"approve","label":"Approve","style":"default"},{"id":"deny","label":"Deny","style":"destructive"}],"auth":"biometric","created_at":1795581172,"expires_at":1795581472}"#,
                    "RIPCORD_APPROVE_BIOMETRIC", "Critical · studio mac", "", .pending
                ),
                (
                    #"{"v":1,"kind":"notice","request_id":"ICEiIyQlJicoKSorLC0uLw","title":"Backup finished","severity":"info","actions":[],"auth":"none","created_at":1795581172,"expires_at":1795667572}"#,
                    "RIPCORD_NOTICE", "studio mac", "", .notice
                ),
                (
                    #"{"v":1,"kind":"approval","request_id":"AAECAwQFBgcICQoLDA0ODw","title":"Run","fields":[{"k":"Agent","v":"Claude"},{"k":"In","v":"~/code"}],"severity":"info","actions":[{"id":"approve","label":"Approve","style":"default"},{"id":"deny","label":"Deny","style":"destructive"}],"auth":"unlock","created_at":1795581172,"expires_at":1795581472}"#,
                    "RIPCORD_APPROVE_UNLOCK", "studio mac", "Agent: Claude\nIn: ~/code", .pending
                ),
            ]
            for c in cases {
                let f = try Fixture()
                let card = try Card.parse(Data(c.card.utf8))
                let outcome = await f.opener.open(
                    try sealedPush(f, card: c.card, card.requestID, card.expiresAt), now: t0 + 10)
                guard case .card(let text, let record) = outcome else {
                    Issue.record("expected card for \(card.title), got \(outcome)")
                    continue
                }
                #expect(text.category == c.category)
                #expect(text.subtitle == c.subtitle)
                #expect(text.body == c.body)
                #expect(text.title == card.title)
                #expect(record.state == c.state)
            }
        }

        private func card(
            _ id: String, severity: String, body: String? = nil, fields: Int = 0, kind: String = "approval"
        ) -> String {
            let bodyPart = body.map { #""body":"\#($0)","# } ?? ""
            let fieldPart =
                fields == 0
                ? "" : #""fields":["# + (1...fields).map { #"{"k":"K\#($0)","v":"v\#($0)"}"# }.joined(separator: ",") + "],"
            return #"{"v":1,"kind":"\#(kind)","request_id":"\#(id)","title":"T",\#(bodyPart)\#(fieldPart)"severity":"\#(severity)","actions":[{"id":"approve","label":"Approve","style":"default"},{"id":"deny","label":"Deny","style":"destructive"}],"auth":"\#(severity == "critical" ? "biometric" : "unlock")","created_at":1795581172,"expires_at":1795581472}"#
        }

        private func text(_ cardText: String) async throws -> (NotificationText, CardRecord) {
            let f = try Fixture()
            let parsed = try Card.parse(Data(cardText.utf8))
            let outcome = await f.opener.open(
                try sealedPush(f, card: cardText, parsed.requestID, parsed.expiresAt), now: t0 + 10)
            guard case .card(let text, let record) = outcome else { throw TestFailure() }
            return (text, record)
        }

        private struct TestFailure: Error {}

        @Test func subtitle_leads_with_the_severity() async throws {
            let id = "AAECAwQFBgcICQoLDA0ODw"
            #expect(try await text(card(id, severity: "critical")).0.subtitle == "Critical · studio mac")
            #expect(try await text(card(id, severity: "warning")).0.subtitle == "Warning · studio mac")
            #expect(try await text(card(id, severity: "info")).0.subtitle == "studio mac")
        }

        @Test func body_lists_up_to_four_fields_after_the_body() async throws {
            let id = "AAECAwQFBgcICQoLDA0ODw"
            let withBody = try await text(card(id, severity: "info", body: "The branch is merged.", fields: 6)).0
            #expect(withBody.body == "The branch is merged.\nK1: v1\nK2: v2\nK3: v3\nK4: v4")
            let noBody = try await text(card(id, severity: "info", fields: 2)).0
            #expect(noBody.body == "K1: v1\nK2: v2")
        }

        @Test func relevance_follows_severity() async throws {
            let id = "AAECAwQFBgcICQoLDA0ODw"
            #expect(try await text(card(id, severity: "critical")).0.relevance == 1.0)
            #expect(try await text(card(id, severity: "warning")).0.relevance == 0.75)
            #expect(try await text(card(id, severity: "info")).0.relevance == 0.25)
        }

        private func notice(_ severity: String) -> String {
            #"{"v":1,"kind":"notice","request_id":"ICEiIyQlJicoKSorLC0uLw","title":"Backup finished","severity":"\#(severity)","actions":[],"auth":"none","created_at":1795581172,"expires_at":1795667572}"#
        }

        @Test func open_approvals_are_time_sensitive() async throws {
            // `card` asks for unlock below critical and biometric at critical.
            let id = "AAECAwQFBgcICQoLDA0ODw"
            for severity in ["info", "warning", "critical"] {
                let (text, record) = try await text(card(id, severity: severity))
                #expect(record.state == .pending, "\(severity)")
                #expect(text.level == .timeSensitive, "\(severity)")
                #expect(text.sound, "\(severity)")
            }
            let biometric = try Card.parse(Data(card(id, severity: "critical").utf8))
            #expect(biometric.auth == .biometric)
            #expect(NotificationOpener.level(biometric, settled: false) == .timeSensitive)
        }

        @Test func settled_approvals_keep_todays_level_and_stay_silent() async throws {
            for state in [CardState.approved, .denied, .answeredElsewhere, .withdrawn, .expired] {
                let f = try Fixture()
                _ = try existing(f, state: state)
                guard case .card(let text, _) = await f.opener.open(f.push(f.valid), now: number(f.valid["now"])) else {
                    Issue.record("expected card for \(state)")
                    continue
                }
                #expect(text.level == .active, "\(state)")
                #expect(!text.sound, "\(state)")
            }
            // A request still waiting when its expiry has come is settled too.
            let f = try Fixture()
            _ = try existing(f, state: .pending)
            guard case .card(let late, _) = await f.opener.open(f.push(f.valid), now: 1_795_581_472) else {
                Issue.record("expected card")
                return
            }
            #expect(late.level == .active)
            #expect(!late.sound)
            let approval = try Card.parse(Data(card("AAECAwQFBgcICQoLDA0ODw", severity: "warning").utf8))
            #expect(NotificationOpener.level(approval, settled: true) == .active)
        }

        @Test func info_notices_are_passive_and_silent() async throws {
            let (text, record) = try await text(notice("info"))
            #expect(record.state == .notice)
            #expect(text.category == "RIPCORD_NOTICE")
            #expect(text.level == .passive)
            #expect(!text.sound)
        }

        @Test func warning_and_critical_notices_stay_active_with_sound() async throws {
            for severity in ["warning", "critical"] {
                let (text, record) = try await text(notice(severity))
                #expect(record.state == .notice, "\(severity)")
                #expect(text.level == .active, "\(severity)")
                #expect(text.sound, "\(severity)")
            }
        }

        @Test func blocked_pushes_stay_active_and_silent() async throws {
            let f = try Fixture()
            var lying = f.push(f.valid)
            var s = lying["s"] as! [String: Any]
            s["s"] = "sender-2"
            lying["s"] = s
            for userInfo in [["s": ["h": hub]] as [AnyHashable: Any], lying] {
                guard case .blocked(let text, _) = await f.opener.open(userInfo, now: number(f.valid["now"])) else {
                    Issue.record("expected blocked")
                    continue
                }
                #expect(text.level == .active)
                #expect(!text.sound)
            }
        }

        @Test func badge_counts_the_new_waiting_request() async throws {
            let f = try Fixture()
            let other = CardRecord(
                hub: hub, inboxID: "inbox-1", senderID: "sender-1", requestID: "earlier", cardBytes: Data([1]),
                state: .pending, pendingAnswer: nil, receivedAt: t0, expiresAt: t0 + 1000, blockedReason: nil)
            try f.archive.put(other)
            let cardText = card("AAECAwQFBgcICQoLDA0ODw", severity: "info")
            let parsed = try Card.parse(Data(cardText.utf8))
            let outcome = await f.opener.open(
                try sealedPush(f, card: cardText, parsed.requestID, parsed.expiresAt), now: t0 + 10)
            guard case .card(let text, _) = outcome else { Issue.record("expected card"); return }
            #expect(text.badge == 2)
        }

        /// A push whose card was sealed by a sender with a fresh key that the fixture trusts as `sender-1` in a
        /// new state.
        private func sealedPush(_ f: Fixture, card text: String, _ requestID: String, _ expiresAt: UInt64) throws
            -> [AnyHashable: Any]
        {
            let senderKey = P256.Signing.PrivateKey()
            try f.state.save(
                AppState(
                    deviceName: "Test iPhone", hubs: [HubRecord(hub: hub, inboxID: "inbox-1", capID: "cap-1")],
                    senders: [
                        SenderRecord(
                            hub: hub, inboxID: "inbox-1", senderID: "sender-1", name: "studio mac",
                            spk: senderKey.publicKey.x963Representation, pairedAt: t0)
                    ]))
            let bytes = Data(text.utf8)
            let signature = try senderKey.signature(
                for: cardSigningMessage(inboxID: "inbox-1", senderID: "sender-1", cardBytes: bytes))
            let plaintext = msg([.bytes(bytes), .bytes(signature.rawRepresentation)])
            let recipient = try P256.KeyAgreement.PublicKey(
                x963Representation: hexBytes(f.root["recipient_kem_pub"] as! String))
            var hpke = try HPKE.Sender(
                recipientKey: recipient, ciphersuite: .P256_SHA256_AES_GCM_256,
                info: cardInfo(inboxID: "inbox-1", senderID: "sender-1"))
            let ct = try hpke.seal(plaintext, authenticating: cardAAD(requestID: requestID, expiresAt: expiresAt))
            let s: [String: Any] = [
                "h": hub, "i": "inbox-1", "s": "sender-1", "r": requestID, "x": expiresAt,
                "e": Base64URL.encode(hpke.encapsulatedKey), "c": Base64URL.encode(ct),
            ]
            return ["s": s]
        }
    }
}

extension Card {
    /// A card as a sender wrote it, with hidden characters in the title, body and a field.
    static var hiddenCharacterCard: Data {
        Data(
            ("{\"v\":1,\"kind\":\"approval\",\"request_id\":\"AAECAwQFBgcICQoLDA0ODw\",\"title\":\"Pay\\u202Eevil\","
                + "\"body\":\"line\\u200Bone\\ntwo\",\"fields\":[{\"k\":\"Ho\\u0000st\",\"v\":\"a\\u2028b\"}],"
                + "\"severity\":\"warning\",\"actions\":[{\"id\":\"approve\",\"label\":\"Approve\",\"style\":\"default\"},"
                + "{\"id\":\"deny\",\"label\":\"Deny\",\"style\":\"destructive\"}],\"auth\":\"unlock\","
                + "\"created_at\":1795581172,\"expires_at\":1795581472}").utf8)
    }
}
