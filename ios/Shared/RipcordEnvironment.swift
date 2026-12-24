import Foundation
import RipcordKit

/// What the app and the notification extension share: where state lives and how a `PhoneContext` is built, so the
/// two processes cannot drift apart. Nothing here logs; nothing about a card, token or key leaves it.
enum RipcordEnvironment {
    /// The app group both processes share (entitlement `com.apple.security.application-groups`).
    static let appGroup = "group.com.northglass.ripcord"

    /// Why the shared environment could not be built.
    enum Failure: Error, Equatable {
        case noAppGroup
        case noKeychainGroup
        /// `RipcordApnsEnvironment` is missing or neither `sandbox` nor `production`.
        case badApnsEnvironment
    }

    /// The app group container; state and cards live under it.
    static func appGroupContainer() throws -> URL {
        guard let url = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: appGroup) else {
            throw Failure.noAppGroup
        }
        return url
    }

    /// The keychain access group, read from the bundle's `RipcordKeychainGroup` (the team prefix is known only at
    /// build time). An empty value or an unexpanded `$(` placeholder is a failure.
    static func keychainGroup(bundle: Bundle) throws -> String {
        guard let group = bundle.object(forInfoDictionaryKey: "RipcordKeychainGroup") as? String,
            !group.isEmpty, !group.contains("$(")
        else { throw Failure.noKeychainGroup }
        return group
    }

    /// The relay URL this build talks to; empty when the build has none.
    static func relayURL(bundle: Bundle) -> String {
        (bundle.object(forInfoDictionaryKey: "RipcordRelayURL") as? String) ?? ""
    }

    /// `sandbox` or `production`; anything else (or nothing) is nil, never a guessed environment.
    static func apnsEnvironment(_ value: String?) -> String? {
        value == "sandbox" || value == "production" ? value : nil
    }

    static func apnsEnvironment(bundle: Bundle) -> String? {
        apnsEnvironment(bundle.object(forInfoDictionaryKey: "RipcordApnsEnvironment") as? String)
    }

    /// A session that keeps nothing on disk: no response cache, no cookies, so no envelope or token is cached.
    static func makeSession() -> URLSession {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.urlCache = nil
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        configuration.httpCookieStorage = nil
        configuration.httpShouldSetCookies = false
        configuration.httpCookieAcceptPolicy = .never
        return URLSession(configuration: configuration)
    }

    /// The stores, keys and clients for this build. Throws when the build has no relay (empty or non-canonical
    /// relay URL, `RelayClient` refuses it), the APNs environment is not `sandbox` or `production`, or the
    /// entitlements are missing.
    static func makePhoneContext(
        bundle: Bundle, apnsToken: @escaping @Sendable () async -> String?
    ) throws -> PhoneContext {
        guard let apnsEnv = apnsEnvironment(bundle: bundle) else { throw Failure.badApnsEnvironment }
        let session = makeSession()
        let root = try appGroupContainer().appendingPathComponent("Ripcord", isDirectory: true)
        return PhoneContext(
            secrets: KeychainSecretStore(accessGroup: try keychainGroup(bundle: bundle)),
            state: StateStore(directory: root.appendingPathComponent("state", isDirectory: true)),
            archive: CardArchive(directory: root.appendingPathComponent("cards", isDirectory: true)),
            keys: keyFactoryForThisBuild(),
            relay: try RelayClient(url: relayURL(bundle: bundle), session: session),
            session: session,
            apnsToken: apnsToken,
            apnsEnv: apnsEnv)
    }
}
