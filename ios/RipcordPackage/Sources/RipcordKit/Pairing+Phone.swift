import Foundation
import RipcordCore

/// Everything a pairing flow needs, injected so tests can stub the network and the keys.
public struct PhoneContext: Sendable {
    /// Where tokens and key handles live.
    public let secrets: SecretStore
    /// The app state: hubs, trusted senders, the device name.
    public let state: StateStore
    /// The card records.
    public let archive: CardArchive
    /// Makes and restores key sets.
    public let keys: KeyFactory
    /// The relay.
    public let relay: RelayClient
    /// The session used for every hub call.
    public let session: URLSession
    /// This phone's APNs token as hex, or nil when push registration has not produced one.
    public let apnsToken: @Sendable () async -> String?
    /// `sandbox` or `production`.
    public let apnsEnv: String

    /// Bundles the dependencies.
    public init(
        secrets: SecretStore, state: StateStore, archive: CardArchive, keys: KeyFactory, relay: RelayClient,
        session: URLSession, apnsToken: @escaping @Sendable () async -> String?, apnsEnv: String
    ) {
        self.secrets = secrets
        self.state = state
        self.archive = archive
        self.keys = keys
        self.relay = relay
        self.session = session
        self.apnsToken = apnsToken
        self.apnsEnv = apnsEnv
    }
}

/// Why a pairing did not finish. Cases carry no keys, tokens or secrets.
public enum PairingError: Error, Equatable, Sendable {
    /// There is no APNs token yet, so the relay cannot be told about this phone.
    case noRelayToken
    /// The person declined at the sender, or this phone cancelled.
    case declined
    /// The pairing slot ran out or is gone.
    case expired
    /// The sender's confirm MAC did not verify; nothing was stored.
    case badConfirmMAC
    /// The notification relay refused this phone (401 or 404) even after registering again once.
    case relayRefused
    /// The hub or the relay failed.
    case network(NetError)
    /// Neither Face ID nor Touch ID is set up on this phone, so it can't make its keys. The slot stays open.
    case biometryNotSetUp
    /// Keys or state could not be read or written; the text names the part.
    case store(String)
}

/// The phone's side of one pairing (SPEC section 4): claim the slot, show the code, wait for the sender's
/// confirmation, verify it, and only then trust the sender.
public actor PairingSession {
    private let invite: Invite
    private let context: PhoneContext
    private let hubClient: HubClient?
    private let timing: Timing
    /// The shortest wait between two confirmation polls when the hub answers at once, in seconds.
    static let minimumPollPause: Double = 2

    private struct Claimed {
        let deviceToken: String
        let inboxID: String
        let transcript: Data
        let code: String
        var expiresAt: UInt64
        /// The cap ID when this session opened a new inbox; nil when it joined an existing one.
        let newCapID: String?
    }
    private var claimed: Claimed?
    private var finished = false
    /// Set when `cancel()` arrives before the claim has finished: the new inbox does not exist for this session
    /// yet, so the claim takes it back itself when it completes.
    private var cancelRequested = false

    /// A session for one invite; `timing` is the clock and the sleep (tests inject their own).
    public init(invite: Invite, context: PhoneContext, timing: Timing = .system) {
        self.invite = invite
        self.context = context
        self.timing = timing
        hubClient = try? HubClient(url: invite.hub, session: context.session)
    }

    // MARK: Claim

    /// Claims the slot and returns the six-digit code to show (SPEC section 4.5). It makes sure the relay knows
    /// this phone, then either joins the phone's inbox on this hub or opens a new one.
    public func claim() async throws -> String {
        if let claimed { return claimed.code }
        if cancelRequested { throw CancellationError() }
        do {
            guard let apns = await context.apnsToken() else { throw PairingError.noRelayToken }
            let relaySecret = try await ensureRelayDevice(apns)
            let result: Claimed
            if let record = try context.state.load().hubs.first(where: { $0.hub == invite.hub }) {
                if let joined = try await join(record) {
                    result = joined
                } else {
                    result = try await openNewInbox(relaySecret)
                }
            } else {
                result = try await openNewInbox(relaySecret)
            }
            claimed = result
            if cancelRequested {
                // A cancel arrived while the claim was in flight: take the new inbox back exactly as a cancel
                // after the claim would, and report the cancellation.
                // The calling task is usually cancelled too, which would fail every network call at once, so the
                // rollback runs in a task of its own.
                await Task { await self.rollBackCancelledPairing() }.value
                throw CancellationError()
            }
            return result.code
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            throw map(error)
        }
    }

    /// True when this session registered the phone with the relay itself, so a 401 or 404 from the relay is a real
    /// error and not a relay that forgot an older registration.
    private var relayIsFresh = false
    private var relayApnsToken = ""

    /// Makes sure the relay knows this phone and returns its device secret. A stored secret that the relay no
    /// longer accepts (a redeployed or reset relay; iOS keeps keychain items across app deletion) is dropped and the
    /// phone registers again, once.
    private func ensureRelayDevice(_ apns: String) async throws -> String {
        relayApnsToken = apns
        let marker = RelayMarker.make(relayURL: context.relay.url, env: context.apnsEnv, apnsToken: apns)
        if let stored = try context.secrets.read(SecretName.relaySecret) {
            let secret = String(decoding: stored, as: UTF8.self)
            if try context.secrets.read(SecretName.relayApns) != marker {
                do {
                    try await context.relay.update(secret: secret, apnsToken: apns, env: context.apnsEnv)
                } catch let error as NetError where error.isGone {
                    return try await reregisterRelay()
                } catch let error as NetError {
                    throw Self.relayError(error)
                }
                try context.secrets.write(SecretName.relayApns, marker)
                try markRelayChecked()
            }
            return secret
        }
        return try await registerRelay()
    }

    private func registerRelay() async throws -> String {
        let marker = RelayMarker.make(relayURL: context.relay.url, env: context.apnsEnv, apnsToken: relayApnsToken)
        let secret: String
        do {
            secret = try await context.relay.register(apnsToken: relayApnsToken, env: context.apnsEnv)
        } catch let error as NetError {
            throw Self.relayError(error)
        }
        try context.secrets.write(SecretName.relaySecret, Data(secret.utf8))
        try context.secrets.write(SecretName.relayApns, marker)
        try markRelayChecked()
        relayIsFresh = true
        return secret
    }

    /// Records that the relay has just answered for this phone, so the upkeep does not repeat the call at once.
    private func markRelayChecked() throws {
        var state = try context.state.load()
        state.relayCheckedAt = UInt64(Date().timeIntervalSince1970)
        try context.state.save(state)
    }

    /// Forgets the stored relay secret and registers again with the current token and environment.
    private func reregisterRelay() async throws -> String {
        try context.secrets.delete(SecretName.relaySecret)
        try context.secrets.delete(SecretName.relayApns)
        return try await registerRelay()
    }

    /// A relay answer of 401 or 404 that survived the one re-registration is the relay refusing this phone;
    /// every other failure keeps its network meaning.
    private static func relayError(_ error: NetError) -> Error {
        error.isGone ? PairingError.relayRefused : error
    }

    private func hub() throws -> HubClient {
        guard let hubClient else { throw NetError.badURL }
        return hubClient
    }

    /// Joins the existing inbox; nil when the hub no longer knows the device token (the record is forgotten
    /// and its capability revoked).
    private func join(_ record: HubRecord) async throws -> Claimed? {
        guard let tokenData = try context.secrets.read(SecretName.hubToken(invite.hub)),
            let handles = try context.secrets.read(SecretName.hubKeys(invite.hub))
        else {
            try await forget(record)
            return nil
        }
        let deviceToken = String(decoding: tokenData, as: UTF8.self)
        let keySet = try context.keys.restore(handles: handles)
        let (keys, transcript, mac) = prepare(keySet)
        let deviceName = try context.state.load().deviceName
        do {
            let claim = try await hub().claim(
                pairingID: invite.pairingID, keys: keys, deviceName: deviceName, mac: mac,
                join: (record.inboxID, deviceToken), pushCap: nil)
            guard claim.inboxID == record.inboxID else { throw NetError.badResponse("inbox_id") }
            return Claimed(
                deviceToken: deviceToken, inboxID: claim.inboxID, transcript: transcript,
                code: pairingCode(transcript: transcript), expiresAt: claim.expiresAt, newCapID: nil)
        } catch let error as NetError {
            guard case .status(let status, _, _) = error else { throw error }
            if status == 401 {
                // The hub no longer accepts this device token.
                try await forget(record)
                return nil
            }
            guard status == 404 else { throw error }
            // A 404 means the inbox is gone or the pairing slot is unknown or expired. Ask the inbox, so a
            // dead invite never unpairs the senders this phone already has.
            do {
                _ = try await hub().senders(inboxID: record.inboxID, deviceToken: deviceToken)
            } catch let probe as NetError where probe.isGone {
                try await forget(record)
                return nil
            }
            throw PairingError.expired
        }
    }

    private func openNewInbox(_ storedSecret: String) async throws -> Claimed {
        let (keySet, handles) = try context.keys.create()
        var relaySecret = storedSecret
        let cap: String, capID: String
        do {
            do {
                (cap, capID) = try await context.relay.newCap(secret: relaySecret)
            } catch let error as NetError where error.isGone && !relayIsFresh {
                // The relay forgot this phone: register again, once. A second refusal is an error.
                relaySecret = try await reregisterRelay()
                (cap, capID) = try await context.relay.newCap(secret: relaySecret)
            }
        } catch let error as NetError {
            throw Self.relayError(error)
        }
        let (keys, transcript, mac) = prepare(keySet)
        let deviceName = try context.state.load().deviceName
        let claim: Claim
        do {
            claim = try await hub().claim(
                pairingID: invite.pairingID, keys: keys, deviceName: deviceName, mac: mac, join: nil, pushCap: cap)
        } catch {
            try? await context.relay.revokeCap(secret: relaySecret, capID: capID)
            // A 404 on the claim of a new inbox is a slot the hub does not know or that has run out.
            if case .status(404, _, _) = error as? NetError { throw PairingError.expired }
            throw error
        }
        guard let deviceToken = claim.deviceToken else {
            try? await context.relay.revokeCap(secret: relaySecret, capID: capID)
            throw NetError.badResponse("device_token")
        }
        // Stored only now that the hub accepted the claim.
        try context.secrets.write(SecretName.hubToken(invite.hub), Data(deviceToken.utf8))
        try context.secrets.write(SecretName.hubKeys(invite.hub), handles)
        do {
            var state = try context.state.load()
            state.hubs.removeAll { $0.hub == invite.hub }
            state.hubs.append(HubRecord(hub: invite.hub, inboxID: claim.inboxID, capID: capID))
            try context.state.save(state)
        } catch {
            try? context.secrets.delete(SecretName.hubToken(invite.hub))
            try? context.secrets.delete(SecretName.hubKeys(invite.hub))
            try? await context.relay.revokeCap(secret: relaySecret, capID: capID)
            throw error
        }
        return Claimed(
            deviceToken: deviceToken, inboxID: claim.inboxID, transcript: transcript,
            code: pairingCode(transcript: transcript), expiresAt: claim.expiresAt, newCapID: capID)
    }

    private func prepare(_ keySet: KeySet) -> (DevicePublicKeys, Data, Data) {
        let keys = keySet.publicKeys
        let transcript = RipcordCore.transcript(
            pairingID: invite.pairingID, hub: invite.hub, sender: invite.sender, device: keys)
        return (keys, transcript, pairingMAC(secret: invite.secret, transcript: transcript))
    }

    /// Removes the hub's record, its senders, token and keys, and revokes its capability (best effort).
    private func forget(_ record: HubRecord) async throws {
        var state = try context.state.load()
        state.hubs.removeAll { $0.hub == record.hub }
        state.senders.removeAll { $0.hub == record.hub && $0.inboxID == record.inboxID }
        try context.state.save(state)
        try context.secrets.delete(SecretName.hubToken(record.hub))
        try context.secrets.delete(SecretName.hubKeys(record.hub))
        if let secret = try context.secrets.read(SecretName.relaySecret) {
            try? await context.relay.revokeCap(secret: String(decoding: secret, as: UTF8.self), capID: record.capID)
        }
    }

    // MARK: Confirmation

    /// Waits for the sender's answer (H4, 25 seconds at a time, until the slot expires), verifies its confirm
    /// MAC, then stores and returns the trusted sender. A transient failure (the hub unreachable, a timeout, a 5xx,
    /// 408 or 429) does not end the wait: it backs off (honouring `Retry-After`, at most 60 seconds, and never
    /// past the slot's remaining time) and tries again until the slot expires, so a network blip never leaves the
    /// computer paired and this phone not. A decline, an expiry or a MAC that does not verify stores no sender, and a new inbox opened for this pairing
    /// is taken back. Any other failure stays final for the caller to report.
    public func waitForConfirmation() async throws -> SenderRecord {
        guard var current = claimed, !finished else { throw PairingError.store("no pairing in progress") }
        do {
            var failures = 0
            while true {
                try Task.checkCancellation()
                if timing.now() > current.expiresAt { throw PairingError.expired }
                let view: DeviceView
                let askedAt = timing.now()
                do {
                    view = try await hub().deviceView(
                        pairingID: invite.pairingID, deviceToken: current.deviceToken, wait: 25)
                    failures = 0
                } catch let error as NetError {
                    if case .status(404, _, _) = error { throw PairingError.expired }
                    guard let pause = Self.transientPause(error, failures: failures) else { throw error }
                    failures += 1
                    // Never sleep past the slot: the computer may have confirmed already, and the next attempt
                    // must still land before `expires_at`.
                    let remaining = secondsBetween(current.expiresAt, timing.now())
                    try await timing.sleep(min(pause, Double(max(1, remaining))))
                    continue
                }
                guard view.inboxID == current.inboxID else { throw NetError.badResponse("inbox_id") }
                current.expiresAt = view.expiresAt
                claimed = current
                switch view.state {
                case "declined":
                    throw PairingError.declined
                case "confirmed":
                    guard let mac = view.confirmMAC, let senderID = view.senderID else {
                        throw NetError.badResponse("confirmed")
                    }
                    do {
                        try verifyConfirmMAC(secret: invite.secret, transcript: current.transcript, mac: mac)
                    } catch {
                        throw PairingError.badConfirmMAC
                    }
                    let record = SenderRecord(
                        hub: invite.hub, inboxID: current.inboxID, senderID: senderID, name: view.senderName,
                        spk: invite.sender.sec1, pairedAt: UInt64(Date().timeIntervalSince1970))
                    var state = try context.state.load()
                    state.senders.removeAll {
                        $0.hub == record.hub && $0.inboxID == record.inboxID && $0.senderID == record.senderID
                    }
                    state.senders.append(record)
                    try context.state.save(state)
                    finished = true
                    return record
                default:
                    // A hub that answers at once would otherwise be asked again in a tight loop.
                    if secondsBetween(timing.now(), askedAt) < Int64(Self.minimumPollPause) {
                        // Never past the slot: a last poll at `expires_at` must still happen.
                        let remaining = secondsBetween(current.expiresAt, timing.now())
                        if remaining > 0 { try await timing.sleep(min(Self.minimumPollPause, Double(remaining))) }
                    }
                    continue
                }
            }
        } catch is CancellationError {
            throw CancellationError()
        } catch let error as PairingError where error == .declined || error == .expired || error == .badConfirmMAC {
            // After a bad MAC the sender did confirm, so the inbox exists on the hub: delete it too.
            await abandon(deleteInbox: error == .badConfirmMAC)
            throw error
        } catch {
            // Any other failure (a bad answer, a save error, a refusal) keeps the claim; the caller may retry or cancel.
            throw map(error)
        }
    }

    /// How long to wait before asking again after `error`, or nil when the error is not transient. Backs off
    /// 1, 2, 4, 8 seconds up to 15; a `Retry-After` raises it, capped at 60 seconds.
    private static func transientPause(_ error: NetError, failures: Int) -> Double? {
        let backoff = Double(min(15, 1 << min(failures, 4)))
        switch error {
        case .unreachable:
            return backoff
        case .status(let status, _, let retryAfter) where status >= 500 || status == 429 || status == 408:
            return retryAfter.map { max(backoff, Double(min($0, 60))) } ?? backoff
        default:
            return nil
        }
    }

    /// Cancels the pairing: tells the hub (H6, best effort) and takes back a new inbox opened for it.
    /// A cancel that arrives while the claim is still in flight is remembered, and the claim rolls itself back when
    /// it completes.
    public func cancel() async {
        guard !finished else { return }
        guard claimed != nil else {
            cancelRequested = true
            return
        }
        await rollBackCancelledPairing()
    }

    private func rollBackCancelledPairing() async {
        guard let current = claimed, !finished else { return }
        try? await hub().decline(pairingID: invite.pairingID, deviceToken: current.deviceToken)
        await abandon(deleteInbox: false)
    }

    /// Ends this pairing without a sender. A new inbox opened for it is forgotten and its capability revoked.
    private func abandon(deleteInbox: Bool) async {
        guard let current = claimed, !finished else { return }
        finished = true
        guard let capID = current.newCapID else { return }
        if deleteInbox {
            try? await hub().deleteInbox(inboxID: current.inboxID, deviceToken: current.deviceToken)
        }
        await forgetOwnInbox(current, capID: capID)
    }

    /// Takes back the inbox this session opened, and only what is still this session's: a later pairing to the same
    /// hub may have stored its own record, token and keys by now, and those are never touched. The capability is
    /// this session's own and is always revoked.
    private func forgetOwnInbox(_ current: Claimed, capID: String) async {
        if var state = try? context.state.load() {
            let ours = { (hub: HubRecord) in
                hub.hub == self.invite.hub && hub.inboxID == current.inboxID && hub.capID == capID
            }
            if state.hubs.contains(where: ours) {
                state.hubs.removeAll(where: ours)
                state.senders.removeAll { $0.hub == self.invite.hub && $0.inboxID == current.inboxID }
                try? context.state.save(state)
            }
        }
        if let stored = try? context.secrets.read(SecretName.hubToken(invite.hub)),
            stored == Data(current.deviceToken.utf8)
        {
            try? context.secrets.delete(SecretName.hubToken(invite.hub))
            try? context.secrets.delete(SecretName.hubKeys(invite.hub))
        }
        if let secret = try? context.secrets.read(SecretName.relaySecret) {
            try? await context.relay.revokeCap(secret: String(decoding: secret, as: UTF8.self), capID: capID)
        }
    }

    private func map(_ error: Error) -> PairingError {
        switch error {
        case let error as PairingError: return error
        case let error as NetError: return .network(error)
        case StorageError.biometryNotSetUp: return .biometryNotSetUp
        case let error as StorageError: return .store(String(describing: error))
        case is DecodingError, is EncodingError: return .store("state")
        default: return .store("keys")
        }
    }
}
