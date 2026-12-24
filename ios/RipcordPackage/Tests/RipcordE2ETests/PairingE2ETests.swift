#if os(macOS)
    import Foundation
    import RipcordCore
    import RipcordKit
    import Testing

    extension E2E {
        @Suite("Pairing end-to-end (real CLI, hub and relay)")
        struct PairingE2ETests {
            private let hub = e2eHub() ?? ""
            private let senderName = "studio mac"

            @Test func pairs_with_the_cli() async throws {
                let phone = try tempPhone(name: "Test iPhone")
                let home = try LocalCLI.newHome()
                let sender = try await pairPhone(phone, home: home, hub: hub, senderName: senderName)
                #expect(sender.name == senderName)
                #expect(sender.hub == hub)
                let state = try phone.state.load()
                #expect(state.senders == [sender])
                #expect(state.hubs.count == 1)
                #expect(try await LocalCLI.devices(home: home).contains("Test iPhone"))
            }

            @Test func a_second_sender_joins_the_same_inbox() async throws {
                let phone = try tempPhone(name: "Test iPhone")
                let first = try await pairPhone(phone, home: try LocalCLI.newHome(), hub: hub, senderName: senderName)
                let second = try await pairPhone(phone, home: try LocalCLI.newHome(), hub: hub, senderName: senderName)
                #expect(first.inboxID == second.inboxID)
                #expect(first.senderID != second.senderID)
                let state = try phone.state.load()
                #expect(state.hubs.count == 1)
                #expect(state.senders.count == 2)
            }

            @Test func setup_pairs_tries_it_and_tells_the_agents() async throws {
                let phone = try tempPhone(name: "Test iPhone")
                let userHome = try E2EScratch.make("ripcord-user")
                for folder in [".claude", ".codex"] {
                    try FileManager.default.createDirectory(
                        at: userHome.appendingPathComponent(folder), withIntermediateDirectories: true)
                }
                let run = try await LocalCLI.setup(
                    home: try LocalCLI.newHome(), userHome: userHome, hub: hub, name: senderName)
                defer { run.stop() }
                let session = PairingSession(invite: try Invite.parse(run.invite), context: phone)
                let code = try await session.claim()
                let waiting = Task { try await session.waitForConfirmation() }
                #expect(try await run.promptCode() == code)
                try await run.answer(true)
                _ = try await waiting.value

                try await run.see("press Return: a test request comes in.")
                try run.type("")
                let item = try await waitForItem(Inbox(context: phone), title: "Is Ripcord working?")
                #expect(item.card?.auth == .unlock)
                #expect(await Answering(context: phone).answer(item, action: "approve", now: now()) == .sent)
                try await run.see("Approved on Test iPhone. It works.")

                try await run.see("Add them? (y for yes")
                // Nothing is there before the yes.
                #expect(try FileManager.default.contentsOfDirectory(atPath: userHome.path).sorted() == [".claude", ".codex"])
                #expect(try FileManager.default.subpathsOfDirectory(atPath: userHome.path).count == 2)
                try run.type("y")
                #expect(try await run.wait() == 0)
                #expect(run.screen.contains("Added. Restart your agents"))
                let skill = "skills/ripcord-ask-before-deploy-publish-delete-pay/SKILL.md"
                for path in [".claude/\(skill)", ".agents/\(skill)", ".codex/rules/ripcord.rules"] {
                    let text = try String(contentsOf: userHome.appendingPathComponent(path), encoding: .utf8)
                    #expect(text.contains("ripcord ask"), "\(path)")
                }
            }

            @Test func declining_at_the_cli_leaves_the_phone_unpaired() async throws {
                let phone = try tempPhone(name: "Test iPhone")
                let run = try await LocalCLI.pair(home: try LocalCLI.newHome(), hub: hub, name: senderName)
                defer { run.stop() }
                let session = PairingSession(invite: try Invite.parse(run.invite), context: phone)
                let code = try await session.claim()
                let waiting = Task { try await session.waitForConfirmation() }
                #expect(try await run.promptCode() == code)
                try await run.answer(false)
                do {
                    _ = try await waiting.value
                    Issue.record("the phone paired after a decline")
                } catch {
                    #expect(error as? PairingError == .declined)
                }
                #expect(try await run.wait() == 1)
                let state = try phone.state.load()
                #expect(state.senders.isEmpty)
                #expect(state.hubs.isEmpty)
            }
        }
    }
#endif
