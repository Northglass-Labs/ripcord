import Foundation
import Testing

@testable import Ripcord

/// Counts the registrations a test's `PushRegistration` asked iOS for.
private actor Registrations {
    private(set) var count = 0
    func add() { count += 1 }
}

@Suite struct PushRegistrationTests {
    /// Without permission no activation asks for a token: it would wait the whole timeout for nothing.
    @Test func without_permission_no_token_is_awaited() async {
        let registrations = Registrations()
        let push = PushRegistration(isAuthorized: { false }, register: { await registrations.add() })
        let clock = ContinuousClock()
        let started = clock.now
        #expect(await push.registeredToken(timeout: 10) == nil)
        #expect(clock.now - started < .seconds(2))
        #expect(await registrations.count == 0)
    }

    @Test func with_permission_the_token_that_arrives_is_returned() async {
        let push = PushRegistration(isAuthorized: { true }, register: {})
        async let token = push.registeredToken(timeout: 10)
        await push.didRegister(deviceToken: Data([0xab, 0x01, 0xff]))
        #expect(await token == "ab01ff")
    }

    /// iOS gives out a token without permission too (its pushes then stay silent), so notifications are optional: the
    /// person is asked, may refuse, and pairs all the same.
    @Test func a_person_who_refuses_notifications_can_still_pair() async throws {
        let asked = Registrations(), registrations = Registrations()
        let push = PushRegistration(
            isAuthorized: { false }, ask: { await asked.add() }, register: { await registrations.add() })
        async let token = push.registerForPairing(timeout: 5)
        for _ in 0..<1000 where await registrations.count == 0 { try await Task.sleep(for: .milliseconds(1)) }
        await push.didRegister(deviceToken: Data([0xab, 0x01, 0xff]))
        #expect(await token == "ab01ff")
        #expect(await asked.count == 1)
    }

    @Test func refreshing_registers_only_with_permission() async {
        let allowed = Registrations(), refused = Registrations()
        #expect(await PushRegistration(isAuthorized: { true }, register: { await allowed.add() }).refreshIfAuthorized())
        #expect(await !PushRegistration(isAuthorized: { false }, register: { await refused.add() }).refreshIfAuthorized())
        #expect(await allowed.count == 1)
        #expect(await refused.count == 0)
    }
}
