import Foundation

/// What the phone stores in `SecretName.relayApns`: the relay and the APNs identity the relay was last told about.
public enum RelayMarker {
    /// `"<relay URL> <environment>:<token>"` as UTF-8. Replaces `"<environment>:<token>"`, so a build that points
    /// at another relay never trusts a registration made with the old one.
    public static func make(relayURL: String, env: String, apnsToken: String) -> Data {
        Data("\(relayURL) \(env):\(apnsToken)".utf8)
    }
}

/// What one upkeep run did.
public enum RelayUpkeepOutcome: Equatable, Sendable {
    /// There is no relay secret: nothing is paired yet. No call.
    case notRegistered
    /// The marker is unchanged and was confirmed within seven days. No call.
    case current
    /// R3 succeeded.
    case confirmed
    /// The relay had forgotten this phone: R2, then R5 and H13 for each hub record. `moved` hubs hold a new
    /// capability; `failed` hubs keep their old record.
    case reregistered(moved: Int, failed: Int)
    /// A transient failure; nothing changed.
    case unavailable
}

/// Keeps the phone's relay registration alive and correct (SPEC section 8.7). The relay forgets a device that stays
/// idle too long, so the app confirms its registration with R3 at least weekly and whenever the APNs token, the
/// environment or the relay URL differ from what the relay was last told. When the relay has forgotten the phone
/// anyway, the phone registers again and gives every hub a new push capability (H13).
public struct RelayUpkeep: Sendable {
    /// Seven days in seconds: the longest the app goes without telling the relay it is still here.
    public static let confirmInterval: UInt64 = 604_800

    /// How long a registration with no hub is left alone, in seconds.
    static let abandonedGrace: UInt64 = 3600

    private let context: PhoneContext

    /// Upkeep for `context`'s relay.
    public init(context: PhoneContext) { self.context = context }

    /// Runs one check. It never throws: a failure is an outcome, and a failed run changes nothing it did not finish.
    /// A hub still waiting for a new capability (`HubRecord.capPending`) is retried on every run, and the run is
    /// never `.current` while one waits.
    public func run(apnsToken: String, now: UInt64) async -> RelayUpkeepOutcome {
        do {
            guard let stored = try context.secrets.read(SecretName.relaySecret) else { return .notRegistered }
            let secret = String(decoding: stored, as: UTF8.self)
            let marker = RelayMarker.make(relayURL: context.relay.url, env: context.apnsEnv, apnsToken: apnsToken)
            let loaded = try context.state.load()
            let checkedAt = loaded.relayCheckedAt
            let hasPending = loaded.hubs.contains { $0.capPending == true }
            if loaded.hubs.isEmpty { return await removeAbandoned(secret: secret, checkedAt: checkedAt, now: now) }
            if try context.secrets.read(SecretName.relayApns) == marker, let checkedAt, checkedAt <= now,
                now - checkedAt <= Self.confirmInterval
            {
                if !hasPending { return .current }
                // The registration is fine; only some hubs still wait for a capability.
                let (moved, failed) = await deliverPending(secret: secret)
                return .reregistered(moved: moved, failed: failed)
            }
            do {
                try await context.relay.update(secret: secret, apnsToken: apnsToken, env: context.apnsEnv)
            } catch let error as NetError where error.isGone {
                return try await reregister(apnsToken: apnsToken, marker: marker, now: now)
            }
            try context.secrets.write(SecretName.relayApns, marker)
            try markChecked(now)
            if hasPending {
                let (moved, failed) = await deliverPending(secret: secret)
                return .reregistered(moved: moved, failed: failed)
            }
            return .confirmed
        } catch {
            return .unavailable
        }
    }

    /// A registration with no hub left (the last hub was left while the relay was out of reach) is removed with R4, so
    /// the relay does not keep a phone that has nothing paired. A registration touched within the last hour is left
    /// alone: pairing registers the phone before its first hub record exists.
    private func removeAbandoned(secret: String, checkedAt: UInt64?, now: UInt64) async -> RelayUpkeepOutcome {
        if let checkedAt, checkedAt <= now, now - checkedAt < Self.abandonedGrace { return .current }
        do {
            try await context.relay.remove(secret: secret)
        } catch let error as NetError where error.isGone {
        } catch {
            return .unavailable
        }
        try? context.secrets.delete(SecretName.relaySecret)
        try? context.secrets.delete(SecretName.relayApns)
        return .notRegistered
    }

    private func reregister(apnsToken: String, marker: Data, now: UInt64) async throws -> RelayUpkeepOutcome {
        let secret = try await context.relay.register(apnsToken: apnsToken, env: context.apnsEnv)
        // Every hub is marked as waiting first, then the new secret and marker are stored, and only then the
        // confirmation time: a failure or a crash at any point leaves a state the next run finishes (R3 with the
        // secret it finds, then a capability for each waiting hub), never one that looks current while hubs hold a
        // dead capability. Capabilities are minted last.
        var state = try context.state.load()
        for index in state.hubs.indices { state.hubs[index].capPending = true }
        try context.state.save(state)
        try context.secrets.write(SecretName.relaySecret, Data(secret.utf8))
        try context.secrets.write(SecretName.relayApns, marker)
        try markChecked(now)
        let (moved, failed) = await deliverPending(secret: secret)
        return .reregistered(moved: moved, failed: failed)
    }

    private enum Delivery { case moved, failed, gone }

    /// Gives every waiting hub a new capability; counts the hubs that took it and the ones that did not. A hub whose
    /// inbox is gone is forgotten (its record, senders, token and keys), as pairing does, and counts as neither.
    private func deliverPending(secret: String) async -> (moved: Int, failed: Int) {
        var moved = 0, failed = 0
        let pending = ((try? context.state.load().hubs) ?? []).filter { $0.capPending == true }
        for record in pending {
            switch await deliver(record, secret: secret) {
            case .moved: moved += 1
            case .failed: failed += 1
            case .gone: break
            }
        }
        return (moved, failed)
    }

    /// One hub: R5, then H13. A hub that does not take the capability keeps its record, still waiting, and the
    /// unused capability is revoked (best effort).
    private func deliver(_ record: HubRecord, secret: String) async -> Delivery {
        guard let access = try? context.access(hub: record.hub, inboxID: record.inboxID),
            let (cap, capID) = try? await context.relay.newCap(secret: secret)
        else { return .failed }
        do {
            try await access.client.setPushCap(inboxID: record.inboxID, deviceToken: access.token, pushCap: cap)
            var state = try context.state.load()
            guard let index = state.hubs.firstIndex(where: { $0.hub == record.hub && $0.inboxID == record.inboxID })
            else {
                try? await context.relay.revokeCap(secret: secret, capID: capID)
                return .failed
            }
            state.hubs[index].capID = capID
            state.hubs[index].capPending = nil
            try context.state.save(state)
            return .moved
        } catch {
            try? await context.relay.revokeCap(secret: secret, capID: capID)
            if (error as? NetError)?.isGone == true {
                // The hub answered 401 or 404: it forgot this phone, so there is nothing to deliver to.
                forget(record)
                return .gone
            }
            return .failed
        }
    }

    private func forget(_ record: HubRecord) {
        guard var state = try? context.state.load() else { return }
        state.hubs.removeAll { $0.hub == record.hub && $0.inboxID == record.inboxID }
        state.senders.removeAll { $0.hub == record.hub && $0.inboxID == record.inboxID }
        guard (try? context.state.save(state)) != nil else { return }
        try? context.secrets.delete(SecretName.hubToken(record.hub))
        try? context.secrets.delete(SecretName.hubKeys(record.hub))
    }

    private func markChecked(_ now: UInt64) throws {
        var state = try context.state.load()
        state.relayCheckedAt = now
        try context.state.save(state)
    }
}
