import UIKit
import UserNotifications

/// Push registration for pairing: asks for notification permission at the first pairing, registers for remote
/// notifications and holds the lowercase hex APNs token the `PhoneContext` hands to the relay.
actor PushRegistration {
    #if DEBUG && targetEnvironment(simulator)
        /// 64 zeros: the token a Debug simulator build uses when registration fails (no App ID yet), so pairing
        /// works locally. Compiled only into Debug simulator builds; Release and device builds do not have it.
        static let placeholderToken = String(repeating: "0", count: 64)
    #endif

    static let shared = PushRegistration()

    private var token: String?
    private var waiters: [UUID: CheckedContinuation<String?, Never>] = [:]
    private let isAuthorized: @Sendable () async -> Bool
    private let ask: @Sendable () async -> Void
    private let register: @Sendable () async -> Void

    /// Registration through iOS: `isAuthorized` reads the notification setting, `ask` shows iOS' question where it has not
    /// been answered yet, and `register` asks for a token.
    /// Tests pass stand-ins.
    init(
        isAuthorized: @escaping @Sendable () async -> Bool = {
            await UNUserNotificationCenter.current().notificationSettings().authorizationStatus == .authorized
        },
        ask: @escaping @Sendable () async -> Void = {
            _ = try? await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound, .badge])
        },
        register: @escaping @Sendable () async -> Void = {
            await MainActor.run { UIApplication.shared.registerForRemoteNotifications() }
        }
    ) {
        self.isAuthorized = isAuthorized
        self.ask = ask
        self.register = register
    }

    /// The token registered so far (or the simulator placeholder after a failed registration), or nil.
    func currentToken() -> String? { token }

    /// The current token, or one that arrives within `timeout` seconds. It never asks for permission: when the person
    /// has not allowed notifications it registers for nothing and returns nil at once, without waiting.
    func registeredToken(timeout: Double) async -> String? {
        if let token { return token }
        guard await refreshIfAuthorized() else { return nil }
        return await waitForToken(timeout: timeout)
    }

    /// Asks for permission where iOS has not asked yet, registers and waits up to `timeout` seconds for the token. The
    /// person's answer does not matter here: iOS gives out a token without permission too and then keeps the pushes silent,
    /// so the phone pairs all the same and shows its requests in the app. Returns the lowercase hex token; nil when the
    /// registration failed (except the Debug simulator placeholder).
    func registerForPairing(timeout: Double = 10) async -> String? {
        if let token { return token }
        await ask()
        await register()
        return await waitForToken(timeout: timeout) ?? fallbackToken()
    }

    /// Registers again at launch when permission was already given, so a changed token reaches the next pairing.
    /// Returns whether it registered.
    @discardableResult
    func refreshIfAuthorized() async -> Bool {
        guard await isAuthorized() else { return false }
        await register()
        return true
    }

    /// From `didRegisterForRemoteNotificationsWithDeviceToken`.
    func didRegister(deviceToken data: Data) {
        let hex = data.map { String(format: "%02x", $0) }.joined()
        token = hex
        finishWaiters(hex)
    }

    /// From `didFailToRegisterForRemoteNotificationsWithError`.
    func didFail() { finishWaiters(nil) }

    private func fallbackToken() -> String? {
        #if DEBUG && targetEnvironment(simulator)
            token = Self.placeholderToken
            return token
        #else
            return nil
        #endif
    }

    private func finishWaiters(_ value: String?) {
        let pending = waiters
        waiters = [:]
        for (_, waiter) in pending { waiter.resume(returning: value) }
    }

    private func waitForToken(timeout: Double) async -> String? {
        if let token { return token }
        let id = UUID()
        return await withCheckedContinuation { continuation in
            waiters[id] = continuation
            Task {
                try? await Task.sleep(for: .seconds(timeout))
                self.expire(id)
            }
        }
    }

    private func expire(_ id: UUID) {
        waiters.removeValue(forKey: id)?.resume(returning: nil)
    }
}
