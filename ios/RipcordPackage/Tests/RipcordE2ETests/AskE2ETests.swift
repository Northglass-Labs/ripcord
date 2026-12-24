#if os(macOS)
    import Foundation
    import RipcordCore
    import RipcordKit
    import Testing

    /// The one phone and the one CLI home that every test of the suite shares, paired on first use.
    private struct Paired: Sendable {
        let phone: PhoneContext
        let home: URL
    }

    private enum Shared {
        static let paired = Task<Paired, Error> {
            let phone = try tempPhone(name: "Test iPhone")
            let home = try LocalCLI.newHome()
            _ = try await pairPhone(phone, home: home, hub: e2eHub() ?? "", senderName: "studio mac")
            return Paired(phone: phone, home: home)
        }
    }

    private func title(_ name: String) -> String { "\(name) \(UUID().uuidString.prefix(8))" }

    extension E2E {
        @Suite("Ask, answer and notify end-to-end (real CLI, hub and relay)")
        struct AskE2ETests {
            private func record(_ paired: Paired, _ item: InboxItem) throws -> CardRecord {
                try #require(
                    try paired.phone.archive.record(
                        hub: item.record.hub, inboxID: item.record.inboxID, requestID: item.record.requestID))
            }

            @Test func approving_exits_zero() async throws {
                let paired = try await Shared.paired.value
                let name = title("Approve")
                let ask = try LocalCLI.ask(home: paired.home, title: name)
                defer { ask.stop() }
                let item = try await waitForItem(Inbox(context: paired.phone), title: name)
                #expect(item.record.state == .pending)
                #expect(item.card?.auth == .unlock)
                #expect(item.senderName == "studio mac")
                #expect(await Answering(context: paired.phone).answer(item, action: "approve", now: now()) == .sent)
                let result = try await ask.result()
                #expect(result.status == 0)
                #expect(result.decision == "approved")
                #expect(result.actionID == "approve")
                #expect(result.device == "Test iPhone")
                #expect(result.requestID == item.record.requestID)
                #expect(result.error == nil)
                #expect(try record(paired, item).state == .approved)
            }

            @Test func denying_exits_one() async throws {
                let paired = try await Shared.paired.value
                let name = title("Deny")
                let ask = try LocalCLI.ask(home: paired.home, title: name)
                defer { ask.stop() }
                let item = try await waitForItem(Inbox(context: paired.phone), title: name)
                #expect(await Answering(context: paired.phone).answer(item, action: "deny", now: now()) == .sent)
                let result = try await ask.result()
                #expect(result.status == 1)
                #expect(result.decision == "denied")
                #expect(result.actionID == "deny")
                #expect(try record(paired, item).state == .denied)
            }

            @Test func critical_needs_the_strict_key_and_gets_it() async throws {
                let paired = try await Shared.paired.value
                let name = title("Critical")
                let ask = try LocalCLI.ask(home: paired.home, title: name, severity: "critical")
                defer { ask.stop() }
                let item = try await waitForItem(Inbox(context: paired.phone), title: name)
                #expect(item.card?.severity == .critical)
                #expect(item.card?.auth == .biometric)
                #expect(await Answering(context: paired.phone).answer(item, action: "approve", now: now()) == .sent)
                // The CLI refuses an answer signed with the wrong key (exit 4), so exit 0 proves the strict key.
                let result = try await ask.result()
                #expect(result.status == 0)
                #expect(result.decision == "approved")
                #expect(result.error == nil)
            }

            @Test func notices_arrive_as_notices() async throws {
                let paired = try await Shared.paired.value
                let name = title("Notice")
                #expect(try await LocalCLI.notify(home: paired.home, title: name, body: "x") == 0)
                let inbox = Inbox(context: paired.phone)
                let item = try await waitForItem(inbox, title: name)
                #expect(item.record.state == .notice)
                #expect(item.card?.kind == .notice)
                #expect(item.card?.actions.isEmpty == true)
                #expect(item.card?.auth == CardAuth.none)
                #expect(item.card?.body == "x")
                #expect(await Answering(context: paired.phone).answer(item, action: "approve", now: now()) == .failed("not_answerable"))
                #expect(try record(paired, item).state == .notice)
            }

            @Test func large_cards_use_fetch_mode() async throws {
                // The card limit is 2048 bytes. The phone gets the envelope from H9 whatever its size, so a card near
                // the limit must open and be answered.
                let paired = try await Shared.paired.value
                let name = title("Large")
                let ask = try LocalCLI.ask(home: paired.home, title: name, body: String(repeating: "x", count: 1740))
                defer { ask.stop() }
                let item = try await waitForItem(Inbox(context: paired.phone), title: name)
                #expect((item.record.cardBytes?.count ?? 0) > 1800)
                #expect((item.record.cardBytes?.count ?? 0) <= 2048)
                #expect(item.card?.body?.count == 1740)
                #expect(await Answering(context: paired.phone).answer(item, action: "approve", now: now()) == .sent)
                #expect(try await ask.result().status == 0)
            }

            @Test func silence_times_out() async throws {
                let paired = try await Shared.paired.value
                let name = title("Silence")
                let ask = try LocalCLI.ask(home: paired.home, title: name, timeout: 2)
                defer { ask.stop() }
                let inbox = Inbox(context: paired.phone)
                let item = try await waitForItem(inbox, title: name, timeout: 5)
                #expect(item.record.state == .pending)
                let result = try await ask.result()
                #expect(result.status == 2)
                #expect(result.decision == "timeout")
                let after = try #require(await inbox.refresh(now: now()).first { $0.card?.title == name })
                #expect(after.record.state == .expired)
                #expect(try record(paired, item).state == .expired)
                #expect(await Answering(context: paired.phone).answer(after, action: "approve", now: now()) == .expired)
            }
        }
    }
#endif
