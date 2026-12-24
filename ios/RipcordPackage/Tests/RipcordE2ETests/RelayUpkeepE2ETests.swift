#if os(macOS)
    import Foundation
    import RipcordCore
    import RipcordKit
    import Testing

    extension E2E {
        @Suite("Relay upkeep end-to-end (real CLI, hub and relay)")
        struct RelayUpkeepE2ETests {
            private let hub = e2eHub() ?? ""

            @Test func reregistration_reaches_the_inbox() async throws {
                let phone = try tempPhone(name: "Test iPhone")
                let home = try LocalCLI.newHome()
                _ = try await pairPhone(phone, home: home, hub: hub, senderName: "studio mac")

                // The relay forgets the phone behind its back (what a long idle period does).
                let secret = String(decoding: try #require(try phone.secrets.read(SecretName.relaySecret)), as: UTF8.self)
                try await phone.relay.remove(secret: secret)

                let before = try await LocalCLI.notifyErrors(home: home, title: "before")
                #expect(before.contains("the push failed (unknown_cap)"))

                let apns = String(repeating: "0", count: 64)
                let now = UInt64(Date().timeIntervalSince1970)
                let outcome = await RelayUpkeep(context: phone).run(apnsToken: apns, now: now + 604_801)
                #expect(outcome == .reregistered(moved: 1, failed: 0))

                // The local relay has no APNs key, so a capability it knows ends at apns_unavailable.
                let after = try await LocalCLI.notifyErrors(home: home, title: "after")
                #expect(after.contains("the push failed (apns_unavailable)"))
            }
        }
    }
#endif
