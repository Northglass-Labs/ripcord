import Foundation

/// Writes `data` to `url` atomically. On iOS the file is protected until the first unlock after boot, so the
/// notification extension can read it while the phone is locked.
func writeProtected(_ data: Data, to url: URL) throws {
    #if os(iOS)
        try data.write(to: url, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
    #else
        try data.write(to: url, options: [.atomic])
    #endif
}

func ensureDirectory(_ url: URL) throws {
    try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
}

/// A hub this phone is paired with: one inbox per hub.
public struct HubRecord: Codable, Sendable, Equatable {
    /// Canonical hub URL.
    public var hub: String
    /// The phone's inbox on that hub.
    public var inboxID: String
    /// The inbox's capability ID.
    public var capID: String
    /// True while the relay has forgotten `capID` and the hub has not yet taken a new capability (H13). The relay
    /// upkeep retries such a hub on every run. nil, as in an older state file, means the capability was delivered.
    public var capPending: Bool?

    /// Creates a record.
    public init(hub: String, inboxID: String, capID: String, capPending: Bool? = nil) {
        self.hub = hub
        self.inboxID = inboxID
        self.capID = capID
        self.capPending = capPending
    }
}

/// A sender this phone trusts for one inbox, stored only after a verified confirm MAC.
public struct SenderRecord: Codable, Sendable, Equatable {
    /// Canonical hub URL.
    public var hub: String
    /// The inbox it is paired with.
    public var inboxID: String
    /// The sender's ID.
    public var senderID: String
    /// A cleaned display name.
    public var name: String
    /// The sender's 65-byte signing key.
    public var spk: Data
    /// When pairing finished, Unix seconds.
    public var pairedAt: UInt64

    /// Creates a record.
    public init(hub: String, inboxID: String, senderID: String, name: String, spk: Data, pairedAt: UInt64) {
        self.hub = hub
        self.inboxID = inboxID
        self.senderID = senderID
        self.name = name
        self.spk = spk
        self.pairedAt = pairedAt
    }
}

/// Everything the app remembers apart from secrets and cards.
public struct AppState: Codable, Sendable, Equatable {
    /// The name this phone gives senders.
    public var deviceName: String
    /// Paired hubs.
    public var hubs: [HubRecord]
    /// Trusted senders.
    public var senders: [SenderRecord]
    /// When the relay last confirmed this phone's registration (Unix seconds); nil before the first confirmation,
    /// and for a state file written before this field existed.
    public var relayCheckedAt: UInt64?

    /// Creates a state; the default is an empty one.
    public init(
        deviceName: String = "iPhone", hubs: [HubRecord] = [], senders: [SenderRecord] = [],
        relayCheckedAt: UInt64? = nil
    ) {
        self.deviceName = deviceName
        self.hubs = hubs
        self.senders = senders
        self.relayCheckedAt = relayCheckedAt
    }
}

/// The app state in one JSON file, `state.json`, in a directory. It holds no mutable state of its own.
public final class StateStore: Sendable {
    private let directory: URL

    /// A store in `directory`, created on first save.
    public init(directory: URL) { self.directory = directory }

    private var file: URL { directory.appendingPathComponent("state.json") }

    /// The saved state; a missing file is an empty state, a damaged one throws and is left alone.
    public func load() throws -> AppState {
        guard FileManager.default.fileExists(atPath: file.path) else { return AppState() }
        return try JSONDecoder().decode(AppState.self, from: Data(contentsOf: file))
    }

    /// Saves the state atomically.
    public func save(_ state: AppState) throws {
        try ensureDirectory(directory)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        try writeProtected(try encoder.encode(state), to: file)
    }
}
