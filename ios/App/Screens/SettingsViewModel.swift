import Foundation
import Observation
import RipcordKit

/// Settings: hubs and their senders, this phone's name, history.
@MainActor @Observable
final class SettingsViewModel {
    private(set) var state = AppState()
    var deviceName = "iPhone"
    var errorMessage: String?

    private let loadState: @MainActor () throws -> AppState
    private let saveDeviceName: @MainActor (String) throws -> Void
    private let removeSenderWith: @MainActor (SenderRecord) async throws -> Void
    private let leaveHubWith: @MainActor (HubRecord) async throws -> Void
    private let clearHistoryWith: @MainActor () throws -> Void

    init(
        loadState: @escaping @MainActor () throws -> AppState,
        saveDeviceName: @escaping @MainActor (String) throws -> Void,
        removeSender: @escaping @MainActor (SenderRecord) async throws -> Void,
        leaveHub: @escaping @MainActor (HubRecord) async throws -> Void,
        clearHistory: @escaping @MainActor () throws -> Void
    ) {
        self.loadState = loadState
        self.saveDeviceName = saveDeviceName
        removeSenderWith = removeSender
        leaveHubWith = leaveHub
        clearHistoryWith = clearHistory
        reload()
    }

    /// True on a device build, where keys live in the Secure Enclave; false on the simulator, which uses software
    /// keys. The same compile-time condition as `keyFactoryForThisBuild()`.
    static var usesSecureEnclave: Bool {
        #if os(iOS) && !targetEnvironment(simulator)
            true
        #else
            false
        #endif
    }

    static var keySummary: String {
        usesSecureEnclave
            ? "This iPhone keeps its signing and decryption keys in the Secure Enclave. They cannot be copied off it."
            : "This simulator build uses software keys. A real iPhone keeps them in the Secure Enclave."
    }

    static let hubSummary =
        "The hub and the relay see inbox IDs, sender IDs, request IDs, sizes and timing. The hub also sees whether you approved or denied, and the names of this iPhone and your computers. The relay holds this phone's push token. They cannot read a card or forge an answer. Your keys stay on this iPhone."

    func senders(of hub: HubRecord) -> [SenderRecord] {
        state.senders.filter { $0.hub == hub.hub && $0.inboxID == hub.inboxID }
    }

    /// "Paired Nov 27, 2026": the date the computer was paired.
    func pairedSince(_ sender: SenderRecord) -> String {
        let date = Date(timeIntervalSince1970: TimeInterval(sender.pairedAt))
        return "Paired \(date.formatted(.dateTime.month(.abbreviated).day().year()))"
    }

    /// The word the Notifications row reads.
    func notificationWord(_ status: NotificationStatus) -> String {
        switch status {
        case .allowed: "Allowed"
        case .off: "Off"
        case .notAsked: "Not asked"
        }
    }

    /// The host of a hub's address, for rows.
    static func host(of hub: HubRecord) -> String { URL(string: hub.hub)?.host() ?? hub.hub }

    func hub(of sender: SenderRecord) -> HubRecord? {
        state.hubs.first { $0.hub == sender.hub && $0.inboxID == sender.inboxID }
    }

    func reload() {
        do {
            state = try loadState()
            deviceName = state.deviceName
        } catch {
            errorMessage = "Ripcord could not read its saved pairings."
        }
    }

    func saveName() {
        let trimmed = deviceName.trimmingCharacters(in: .whitespacesAndNewlines)
        let name = trimmed.isEmpty ? "iPhone" : displayName(trimmed)
        do {
            try saveDeviceName(name)
            deviceName = name
        } catch {
            errorMessage = "Ripcord could not save the name."
        }
        reload()
    }

    func remove(_ sender: SenderRecord) async {
        do {
            try await removeSenderWith(sender)
        } catch {
            errorMessage = "Ripcord could not reach the hub to remove \(sender.name). Nothing changed; try again."
        }
        reload()
    }

    func leave(_ hub: HubRecord) async {
        do {
            try await leaveHubWith(hub)
        } catch {
            errorMessage = "Ripcord could not reach the hub to leave it. Nothing changed; try again."
        }
        reload()
    }

    func clearHistory() {
        do {
            try clearHistoryWith()
        } catch {
            errorMessage = "Ripcord could not clear the history."
        }
    }
}
