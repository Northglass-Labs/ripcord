import Foundation
import Observation
import RipcordCore
import RipcordKit

/// What a pairing needs from `PairingSession`, so tests can stand in for it.
protocol PairingDriving: Sendable {
    func claim() async throws -> String
    func waitForConfirmation() async throws -> SenderRecord
    func cancel() async
}

extension PairingSession: PairingDriving {}

/// A pairing that cannot start, for a build without storage or relay.
struct UnavailablePairing: PairingDriving {
    func claim() async throws -> String { throw PairingError.store("unavailable") }
    func waitForConfirmation() async throws -> SenderRecord { throw PairingError.store("unavailable") }
    func cancel() async {}
}

/// The Pair screen: an invite in, a code to compare, then a trusted sender or an error in plain words.
@MainActor @Observable
final class PairViewModel {
    enum Phase: Equatable {
        case entering
        case claiming
        case showingCode(String)
        case paired(String)
        case failed(String)
    }

    static let confirmSentence = "Check that your computer shows the same code, then confirm there."
    static let notAnInvite =
        "That is not a Ripcord pairing link. Run ripcord setup on your computer, then scan its code or copy the ripcord://pair link."

    private(set) var phase: Phase
    /// The host of the hub being connected to, for "Connecting to <host>"; nil before a pairing starts.
    private(set) var hubHost: String?
    var deviceName: String

    private let prepare: @MainActor () async -> Bool
    private let saveDeviceName: @MainActor (String) throws -> Void
    private let makeSession: @MainActor (Invite) -> PairingDriving
    private var session: PairingDriving?
    private var task: Task<Void, Never>?
    /// Which run of `begin` there is, so a cancel is tied to the run it stopped and cannot leak into the next.
    private var run = 0
    private var cancelledThrough = 0
    /// True while `reset()` waits for the old session's cleanup; a second Try again tap or a new pairing waits for it.
    private var isResetting = false
    /// The cleanup of the previous session, in flight: a new pairing starts only after it has finished, so an old
    /// session's rollback can never touch the new one's keys, token or record.
    private var cleanup: Task<Void, Never>?
    /// True while `session` may hold a half-made pairing (a claimed slot, a new inbox) that nothing has taken
    /// back yet: set when a session starts, cleared once it is paired or cancelled.
    private var needsCancel = false

    /// - Parameters:
    ///   - prepare: asks for notification permission and push registration; false when there is no token.
    ///   - saveDeviceName: stores the name the sender will see, before the claim reads it.
    ///   - makeSession: one `PairingSession` per invite.
    ///   - initialPhase: where the screen starts; fixtures open it in a later phase.
    init(
        deviceName: String, prepare: @escaping @MainActor () async -> Bool,
        saveDeviceName: @escaping @MainActor (String) throws -> Void,
        makeSession: @escaping @MainActor (Invite) -> PairingDriving,
        initialPhase: Phase = .entering
    ) {
        phase = initialPhase
        self.deviceName = deviceName
        self.prepare = prepare
        self.saveDeviceName = saveDeviceName
        self.makeSession = makeSession
    }

    // MARK: Code display

    /// Six digits as two groups of three.
    static func groups(_ code: String) -> [String] {
        guard code.count == 6 else { return [code] }
        return [String(code.prefix(3)), String(code.suffix(3))]
    }

    static func display(_ code: String) -> String { groups(code).joined(separator: " ") }

    /// The host of a hub URL, or the text itself when it has none.
    static func host(of hub: String) -> String { URL(string: hub)?.host() ?? hub }

    /// The groups of the code on screen; empty when no code is showing.
    var codeGroups: [String] {
        if case .showingCode(let code) = phase { return Self.groups(code) }
        return lastCode.map(Self.groups) ?? []
    }
    private var lastCode: String?

    // MARK: Errors

    static func message(for error: Error) -> String {
        guard let error = error as? PairingError else {
            return "Pairing did not finish. Start again with a new code on your computer."
        }
        switch error {
        case .declined: return "The pairing was declined, so nothing was paired."
        case .expired: return "The pairing code ran out of time. Start again on your computer to get a new one."
        case .badConfirmMAC:
            return "Your computer's confirmation did not check out, so nothing was paired. Start again on your computer."
        case .noRelayToken:
            return "Apple's push service did not answer, so this iPhone could not be registered. Check the connection, then try again."
        case .relayRefused:
            return "The notification relay did not accept this iPhone. Try again; if it keeps happening, remove Ripcord's data from Settings."
        case .network: return "Ripcord could not reach the hub. Check the connection and try again."
        case .biometryNotSetUp:
            return "Ripcord needs Face ID or Touch ID, and neither is set up on this iPhone. Set one up in the iPhone's Settings, then pair again."
        case .store: return "Ripcord could not save the pairing on this iPhone."
        }
    }

    // MARK: Flow

    /// Pasted or scanned text: only a `ripcord://pair?` link starts a pairing.
    func submit(text: String) {
        guard phase == .entering else { return }
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let invite = try? Invite.parse(trimmed) else {
            phase = .failed(Self.notAnInvite)
            return
        }
        start(invite: invite)
    }

    /// Starts the pairing in a task the model owns, so `cancel()` can stop it.
    func start(invite: Invite) {
        task = Task { await begin(invite: invite) }
    }

    /// Runs one pairing to its end: permission and token, claim, code, confirmation.
    func begin(invite: Invite) async {
        guard phase == .entering, !isResetting else { return }
        run += 1
        let mine = run
        let cancelled = { [self] in cancelledThrough >= mine }
        lastCode = nil
        hubHost = Self.host(of: invite.hub)
        phase = .claiming
        // The previous session's cleanup finishes first.
        await cleanup?.value
        if cancelled() { return }
        guard await prepare() else {
            if !cancelled() { phase = .failed(Self.message(for: PairingError.noRelayToken)) }
            return
        }
        if cancelled() { return }
        do {
            try saveDeviceName(cleanName(deviceName))
        } catch {
            phase = .failed(Self.message(for: PairingError.store("state")))
            return
        }
        let session = makeSession(invite)
        self.session = session
        needsCancel = true
        let code: String
        do {
            code = try await session.claim()
        } catch {
            // A cancel during the claim is remembered by the session, which takes the new inbox back itself.
            if cancelled() { await cancelSession() } else { phase = .failed(Self.message(for: error)) }
            return
        }
        if cancelled() {
            await cancelSession()
            return
        }
        lastCode = code
        phase = .showingCode(code)
        do {
            let sender = try await session.waitForConfirmation()
            needsCancel = false
            if !cancelled() { phase = .paired(sender.name) }
        } catch {
            // A cancelled wait throws `CancellationError`, which alone does not roll back a new inbox. After a
            // final failure the session stays until Try again, Cancel or leaving the screen takes it back.
            if cancelled() { await cancelSession() } else { phase = .failed(Self.message(for: error)) }
        }
    }

    /// Cancel declines the pairing and takes back any new inbox, also after a failure. Safe to call at any phase.
    func cancel() async {
        guard isBusy || needsCancel else { return }
        cancelledThrough = run
        let running = task
        running?.cancel()
        phase = .entering
        // The next pairing waits for all of this, including the running pairing's own end.
        await runCleanup { [self] in
            await cancelSession()
            await running?.value
        }
    }

    /// Takes the session's half-made pairing back, once, and waits for it; a new pairing waits for it too.
    private func release() async {
        await runCleanup { [self] in await cancelSession() }
    }

    /// Runs `body` after any cleanup already under way, and records it as the one a new pairing waits for.
    private func runCleanup(_ body: @escaping @MainActor () async -> Void) async {
        let previous = cleanup
        let work = Task { @MainActor in
            await previous?.value
            await body()
        }
        cleanup = work
        await work.value
    }

    /// Asks the session to take its half-made pairing back. Only the first call does anything.
    private func cancelSession() async {
        guard needsCancel, let session else { return }
        needsCancel = false
        await session.cancel()
    }

    /// True while a pairing is under way (claiming or showing the code), so leaving the screen must cancel it.
    var isBusy: Bool {
        switch phase {
        case .claiming, .showingCode: true
        case .entering, .paired, .failed: false
        }
    }

    /// Back to the start after an error. The failed session is cancelled first, so the next try starts clean.
    func reset() async {
        guard phase != .claiming, !isResetting else { return }
        isResetting = true
        defer { isResetting = false }
        await release()
        task = nil
        session = nil
        lastCode = nil
        phase = .entering
    }

    private func cleanName(_ raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? "iPhone" : displayName(trimmed)
    }
}
