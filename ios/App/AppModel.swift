import Foundation
import Observation
import RipcordKit
import UIKit
import UserNotifications

/// The app's single source of truth: the `PhoneContext` for this build, or the reason there is none.
@MainActor @Observable
final class AppModel {
    /// What the screens say when the build has no usable relay.
    static let noRelayMessage = "This build has no relay"
    /// What the screens say when a build setting is missing or unknown.
    static let misconfiguredMessage = "This build is misconfigured"

    /// Everything pairing and the inbox need; nil when the build cannot run (see `problem`).
    private(set) var context: PhoneContext?
    /// The list of cards; nil when there is no context.
    private(set) var inbox: Inbox?
    /// Signs and sends answers; nil when there is no context.
    private(set) var answering: Answering?
    /// A line for the user when `context` is nil.
    private(set) var problem: String?
    private let push: PushRegistration
    /// Whether notifications can reach the lock screen. Read at launch and each time the app returns to the foreground.
    private(set) var notificationStatus: NotificationStatus = .allowed
    /// What can keep a request from being noticed although notifications are allowed. Read together with the status.
    private(set) var notificationGaps: [NotificationGap] = []
    /// The screens pushed on the inbox (inbox item IDs); a tapped notification sets it.
    var route: [String] = []

    #if DEBUG
        /// The fixture scenario this Debug build runs, when launched with `-RipcordFixture <name>`; nil otherwise.
        let fixture: FixtureScenario?
        /// The in-memory stand-in for storage and answering in fixture mode.
        let fixtureStore: FixtureStore?
        /// The biometry a fixture's requests name (`-RipcordFixtureBiometry`); nil uses this device's.
        let fixtureBiometry: BiometryKind?

        /// The app's one model. The notification delegate and the window share it.
        static let shared: AppModel =
            FixtureScenario.from(arguments: CommandLine.arguments).map { AppModel(fixture: $0) } ?? AppModel()
    #else
        /// The app's one model. The notification delegate and the window share it.
        static let shared = AppModel()
    #endif

    /// Shows one request (an inbox item ID) or, with nil, the inbox. `replaced` runs when the request takes the place of
    /// another one: nothing is pushed then, so nothing else would tell VoiceOver.
    func show(itemID: String?, replaced: @MainActor () -> Void = Announce.newScreen) {
        let takesAPlace = itemID != nil && !route.isEmpty && route.last != itemID
        route = itemID.map { [$0] } ?? []
        if takesAPlace { replaced() }
    }

    /// Pairing is available only with a usable relay and storage.
    var canPair: Bool {
        #if DEBUG
            if fixture != nil { return true }
        #endif
        return context != nil
    }

    #if DEBUG
        /// A model that runs one fixture scenario: no relay, storage or network, and `route` set to the scenario's
        /// request. The marker is read here so the linker keeps it in Debug builds. `arguments` are the launch
        /// arguments the fixture options come from.
        init(fixture scenario: FixtureScenario, arguments: [String] = CommandLine.arguments) {
            precondition(!Fixtures.marker.isEmpty)
            FixtureClock.apply(arguments: arguments)
            push = .shared
            fixture = scenario
            fixtureBiometry = FixtureScenario.biometry(arguments: arguments)
            fixtureStore = FixtureStore(scenario: scenario, now: { UInt64(Date().timeIntervalSince1970) })
            route = Fixtures.openedItemID(for: scenario).map { [$0] } ?? []
            notificationStatus =
                scenario == .notificationsOff || FixtureScenario.forcesNotificationsOff(arguments: arguments)
                ? .off : .allowed
            notificationGaps = FixtureScenario.notificationGaps(arguments: arguments)
        }

        /// True when this fixture scenario opens the pairing sheet at launch.
        var fixtureOpensPairing: Bool { fixture.flatMap { Fixtures.pairPhase(for: $0) } != nil }
    #endif

    init(bundle: Bundle = .main, push: PushRegistration = .shared) {
        self.push = push
        #if DEBUG
            fixture = nil
            fixtureStore = nil
            fixtureBiometry = nil
        #endif
        guard !RipcordEnvironment.relayURL(bundle: bundle).isEmpty else {
            problem = Self.noRelayMessage
            return
        }
        do {
            let context = try RipcordEnvironment.makePhoneContext(bundle: bundle) { await push.currentToken() }
            self.context = context
            inbox = Inbox(context: context)
            answering = Answering(context: context)
        } catch RipcordEnvironment.Failure.badApnsEnvironment {
            problem = Self.misconfiguredMessage
        } catch is RipcordEnvironment.Failure {
            problem = "Ripcord cannot open its storage"
        } catch {
            // `RelayClient` refuses a relay URL that is not canonical (SPEC 4.2).
            problem = Self.noRelayMessage
        }
    }

    /// Reads the system's notification setting. A fixture model keeps the status its scenario set.
    func refreshNotificationStatus() async {
        #if DEBUG
            if fixture != nil { return }
        #endif
        let settings = await UNUserNotificationCenter.current().notificationSettings()
        notificationStatus = NotificationStatus.from(settings.authorizationStatus)
        notificationGaps = NotificationGap.all(
            timeSensitive: settings.timeSensitiveSetting, lockScreen: settings.lockScreenSetting,
            banners: settings.alertSetting, sounds: settings.soundSetting)
    }

    /// Whether any computer is paired. A failed read counts as none: the first run is harmless to show again.
    var hasPairings: Bool {
        #if DEBUG
            if let store = fixtureStore { return !store.state.hubs.isEmpty }
        #endif
        return ((try? context?.state.load())??.hubs.isEmpty) == false
    }

    /// Whether the first run shows now. A fixture shows it only for `first-run`; every other scenario counts as complete.
    func shouldShowFirstRun(defaults: UserDefaults = .standard) -> Bool {
        #if DEBUG
            if let fixture { return fixture == .firstRun }
        #endif
        return FirstRun.shouldShow(defaults: defaults, hasPairings: hasPairings)
    }

    /// Asks for notification permission with the system prompt, registers for pushes when allowed, and reads the
    /// resulting status. A fixture model allows without asking.
    func requestNotifications() async -> NotificationStatus {
        #if DEBUG
            if fixture != nil {
                notificationStatus = .allowed
                return notificationStatus
            }
        #endif
        let granted =
            (try? await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound, .badge]))
            ?? false
        if granted { UIApplication.shared.registerForRemoteNotifications() }
        await refreshNotificationStatus()
        return notificationStatus
    }

    /// Keeps the relay registration alive: confirms it weekly, tells the relay about a changed token, and registers
    /// again (moving every inbox to a new capability) when the relay has forgotten this phone. Quiet when there is
    /// nothing paired, no permission or no token. A fixture model does nothing.
    func refreshRelay() async {
        #if DEBUG
            if fixture != nil { return }
        #endif
        guard let context, let token = await push.registeredToken(timeout: 10) else { return }
        _ = await RelayUpkeep(context: context).run(apnsToken: token, now: UInt64(Date().timeIntervalSince1970))
    }

    /// Called at the first pairing: asks for notification permission, registers, and waits for the token.
    /// Returns false when push registration failed (then pairing cannot give the relay a token).
    func prepareForPairing() async -> Bool {
        await push.registerForPairing() != nil
    }

    /// Registers the notification categories (SPEC section 5.3) from the package's table. An option name the
    /// mapper does not know stops the app at launch: the options are the lock-screen authentication boundary, and
    /// a dropped `authenticationRequired` would let Approve run on a locked phone.
    static func registerCategories() {
        do {
            UNUserNotificationCenter.current().setNotificationCategories(try notificationCategories())
        } catch {
            preconditionFailure("unknown notification action option: \(error)")
        }
    }

    /// The categories exactly as the app registers them.
    nonisolated static func notificationCategories(
        from table: [(id: String, actions: [(id: String, title: String, options: [String])])] =
            NotificationOpener.categories
    ) throws -> Set<UNNotificationCategory> {
        Set(
            try table.map { category in
                UNNotificationCategory(
                    identifier: category.id,
                    actions: try category.actions.map { action in
                        UNNotificationAction(
                            identifier: action.id, title: action.title, options: try options(action.options))
                    },
                    intentIdentifiers: [], options: [])
            })
    }

    /// An option name the table used that this mapper does not know.
    struct UnknownOption: Error, Equatable { let name: String }

    /// Maps the table's option names; an unknown name throws, never drops silently.
    nonisolated static func options(_ names: [String]) throws -> UNNotificationActionOptions {
        var result: UNNotificationActionOptions = []
        for name in names {
            switch name {
            case "authenticationRequired": result.insert(.authenticationRequired)
            case "destructive": result.insert(.destructive)
            case "foreground": result.insert(.foreground)
            default: throw UnknownOption(name: name)
            }
        }
        return result
    }
}
