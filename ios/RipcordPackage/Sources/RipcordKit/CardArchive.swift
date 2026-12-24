import Foundation
import RipcordCore
import os

/// Where a card stands.
public enum CardState: String, Codable, Sendable {
    /// Waiting for a person.
    case pending
    /// A decision is signed and being posted.
    case answering
    /// Approved.
    case approved
    /// Denied.
    case denied
    /// Decided on another device.
    case answeredElsewhere
    /// Cancelled by its sender.
    case withdrawn
    /// Past its expiry.
    case expired
    /// A notice, with nothing to answer.
    case notice
    /// Failed a check; kept without content.
    case blocked
}

/// One card the phone knows about.
public struct CardRecord: Codable, Sendable, Equatable {
    /// Canonical hub URL.
    public var hub: String
    /// The inbox it arrived in.
    public var inboxID: String
    /// The sender that signed it.
    public var senderID: String
    /// The request ID.
    public var requestID: String
    /// The card's bytes; nil for a blocked card.
    public var cardBytes: Data?
    /// Where it stands.
    public var state: CardState
    /// A signed decision not yet posted.
    public var pendingAnswer: Data?
    /// When it arrived, Unix seconds.
    public var receivedAt: UInt64
    /// The card's `expires_at`, Unix seconds.
    public var expiresAt: UInt64
    /// Why it was blocked, if it was.
    public var blockedReason: String?

    /// Creates a record.
    public init(
        hub: String, inboxID: String, senderID: String, requestID: String, cardBytes: Data?, state: CardState,
        pendingAnswer: Data?, receivedAt: UInt64, expiresAt: UInt64, blockedReason: String?
    ) {
        self.hub = hub
        self.inboxID = inboxID
        self.senderID = senderID
        self.requestID = requestID
        self.cardBytes = cardBytes
        self.state = state
        self.pendingAnswer = pendingAnswer
        self.receivedAt = receivedAt
        self.expiresAt = expiresAt
        self.blockedReason = blockedReason
    }
}

extension CardRecord {
    /// True while a person can still answer: pending and not past the expiry (the expiry second still counts).
    public func isWaitingForAnswer(now: UInt64) -> Bool { state == .pending && now <= expiresAt }

    /// The inbox item ID of this record: hub, inbox and request.
    public var itemID: String { Self.itemID(hub: hub, inboxID: inboxID, requestID: requestID) }

    /// The one place that spells the inbox item ID, so the inbox list and a tapped notification always name a
    /// request the same way.
    public static func itemID(hub: String, inboxID: String, requestID: String) -> String {
        "\(hub)/\(inboxID)/\(requestID)"
    }
}

/// Card records, one JSON file each in a directory, so the app and its extension never rewrite each other's
/// records. It holds no mutable state of its own.
public final class CardArchive: Sendable {
    private let directory: URL
    var directoryPathForTests: String { directory.path }
    /// One lock for every archive in the process, so two instances over the same directory cannot interleave a
    /// read-modify-write. Across processes the only write that can collide is `create`, which never replaces.
    private static let writeLock = OSAllocatedUnfairLock()

    /// An archive in `directory`, created on first write.
    public init(directory: URL) { self.directory = directory }

    private func file(hub: String, inboxID: String, requestID: String) -> URL {
        let key = Data("\(hub)\n\(inboxID)\n\(requestID)".utf8)
        let name = sha256(key).map { String(format: "%02x", $0) }.joined()
        return directory.appendingPathComponent(name + ".json")
    }

    private func file(for record: CardRecord) -> URL {
        file(hub: record.hub, inboxID: record.inboxID, requestID: record.requestID)
    }

    private func recordFiles() throws -> [URL] {
        guard FileManager.default.fileExists(atPath: directory.path) else { return [] }
        return try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
            .filter { $0.pathExtension == "json" }
    }

    private func encode(_ record: CardRecord) throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        return try encoder.encode(record)
    }

    /// Writes the record atomically, replacing one for the same hub, inbox and request. Use it only for a record the
    /// caller owns; a new record goes through `create`, a change to an existing one through `update`.
    public func put(_ record: CardRecord) throws {
        try Self.writeLock.withLock {
            try ensureDirectory(directory)
            try writeProtected(try encode(record), to: file(for: record))
        }
    }

    /// Stores a new record only if none exists for its hub, inbox and request; an existing record is never replaced,
    /// even by another process (the data goes to a temporary file in the directory and is then hard-linked into place,
    /// which fails with `EEXIST` when the record is there). Returns true when the record was created and false when
    /// one already existed, in which case the caller keeps the existing one.
    public func create(_ record: CardRecord) throws -> Bool {
        try Self.writeLock.withLock {
            try ensureDirectory(directory)
            let temporary = directory.appendingPathComponent(".new-\(UUID().uuidString).tmp")
            try writeProtected(try encode(record), to: temporary)
            defer { try? FileManager.default.removeItem(at: temporary) }
            if link(temporary.path, file(for: record).path) == 0 { return true }
            let code = errno
            if code == EEXIST { return false }
            throw POSIXError(POSIXErrorCode(rawValue: code) ?? .EIO)
        }
    }

    /// The record for this hub, inbox and request, or nil when there is none; a damaged file throws.
    public func record(hub: String, inboxID: String, requestID: String) throws -> CardRecord? {
        let url = file(hub: hub, inboxID: inboxID, requestID: requestID)
        guard FileManager.default.fileExists(atPath: url.path) else { return nil }
        return try JSONDecoder().decode(CardRecord.self, from: Data(contentsOf: url))
    }

    /// Reads the record again and, only if its state is one of `allowed`, applies `change` and writes it back.
    /// Returns the stored record, or nil when there is none or its state is not allowed. Callers use this so a
    /// slow network call never overwrites a newer state that another task wrote meanwhile.
    @discardableResult
    func update(
        hub: String, inboxID: String, requestID: String, from allowed: Set<CardState>,
        _ change: (inout CardRecord) -> Void
    ) throws -> CardRecord? {
        try Self.writeLock.withLockUnchecked {
            guard var current = try record(hub: hub, inboxID: inboxID, requestID: requestID),
                allowed.contains(current.state)
            else { return nil }
            change(&current)
            try ensureDirectory(directory)
            try writeProtected(try encode(current), to: file(for: current))
            return current
        }
    }

    /// Reads and decodes one record file; nil when it cannot be read or decoded. A damaged file is left on disk:
    /// nothing here deletes what it cannot understand.
    private func readableRecord(_ url: URL) -> CardRecord? {
        guard let data = try? Data(contentsOf: url) else { return nil }
        return try? JSONDecoder().decode(CardRecord.self, from: data)
    }

    /// Deletes every record of one inbox. A damaged file is skipped.
    public func remove(hub: String, inboxID: String) throws {
        try Self.writeLock.withLock {
            for url in try recordFiles() {
                guard let record = readableRecord(url) else { continue }
                if record.hub == hub && record.inboxID == inboxID { try FileManager.default.removeItem(at: url) }
            }
        }
    }

    /// Every readable record. A record file that cannot be read or decoded is skipped (and left on disk), so one
    /// damaged file never hides the rest.
    public func all() throws -> [CardRecord] {
        try recordFiles().compactMap { readableRecord($0) }
            .sorted { ($0.receivedAt, $0.requestID) < ($1.receivedAt, $1.requestID) }
    }

    /// How many records are waiting for an answer at `now` (the rule of `CardRecord.isWaitingForAnswer`); the
    /// number the app icon badge shows. A damaged file is skipped.
    public func waitingCount(now: UInt64) throws -> Int {
        try recordFiles().compactMap { readableRecord($0) }.filter { $0.isWaitingForAnswer(now: now) }.count
    }

    /// Deletes records whose `expiresAt + 604800` is before `now`. A damaged file is skipped.
    public func purge(now: UInt64) throws {
        try Self.writeLock.withLock {
            for url in try recordFiles() {
                guard let record = readableRecord(url) else { continue }
                if record.expiresAt < now && now - record.expiresAt > 604_800 {
                    try FileManager.default.removeItem(at: url)
                }
            }
        }
    }

    /// Deletes history: every record except one still waiting for a person (`pending` and not yet expired at `now`)
    /// or holding a signed answer that the hub has not acknowledged (`answering`). A `pending` record whose card
    /// has expired can never be answered, so it is history. A damaged file is skipped.
    public func clear(now: UInt64) throws {
        try Self.writeLock.withLock {
            for url in try recordFiles() {
                guard let record = readableRecord(url) else { continue }
                if record.state == .answering || (record.state == .pending && now <= record.expiresAt) { continue }
                try FileManager.default.removeItem(at: url)
            }
        }
    }
}
