#if DEBUG
import Foundation
import RipcordCore
import RipcordKit

/// The data behind every `FixtureScenario`. Cards are real parsed cards: each is JSON in the shape of the spec's
/// sample card, run through `Card.parse`. Compiled into Debug builds only.
enum Fixtures {
    /// A string that exists only in fixture code. `scripts/ios-release.sh` refuses a binary that contains it, and
    /// the fixture model references it so the linker keeps it in Debug builds.
    static let marker = "ripcord-fixture-build"

    static let hub = "https://hub.example.net"
    static let inboxID = "fixture-inbox"
    private static let studioSender = (id: "sender-studio", name: "studio mac")
    private static let ciSender = (id: "sender-ci", name: "CI runner")

    // Request numbers: each builds a fixed, valid request ID, so a scenario can name the item it opens.
    private enum N {
        static let critical = 1, warning = 2, approved = 3, denied = 4, expired = 5, withdrawn = 6
        static let elsewhere = 7, notice = 8, blocked = 9, long = 10, expiring = 11, command = 12
        static let missing = 9_999, manyPending = 100, manyPast = 1000
    }

    // MARK: Scenarios

    /// `expiringSeconds` is how long after `now` the `request-expiring` request expires.
    static func items(for scenario: FixtureScenario, now: UInt64, expiringSeconds: UInt64 = 4) -> [InboxItem] {
        switch scenario {
        case .firstRun, .empty, .emptyUnpaired, .pairStart, .pairCode, .pairPaired, .pairFailed: []
        case .inboxMany: many(now: now)
        case .requestLong: mixed(now: now) + [long(now: now)]
        case .requestCommand: mixed(now: now) + [command(now: now)]
        case .requestExpiring: mixed(now: now) + [expiring(now: now, seconds: expiringSeconds)]
        case .inboxMixed, .notificationsOff, .requestWarning, .requestCritical, .requestNotice, .requestApproved,
            .requestBlocked, .requestCold, .requestMissing, .settingsPaired:
            mixed(now: now)
        }
    }

    /// `first-run` and `empty-unpaired` have no pairings; every other scenario has one hub with two senders.
    static func state(for scenario: FixtureScenario) -> AppState {
        guard scenario != .firstRun, scenario != .emptyUnpaired else { return AppState() }
        return AppState(
            deviceName: "iPhone",
            hubs: [HubRecord(hub: hub, inboxID: inboxID, capID: "fixture-cap")],
            senders: [studioSender, ciSender].map {
                SenderRecord(
                    hub: hub, inboxID: inboxID, senderID: $0.id, name: $0.name, spk: Data(repeating: 4, count: 65),
                    pairedAt: 1_790_000_000)
            })
    }

    /// The inbox item a `request-*` scenario opens. `request-missing` opens one the inbox does not hold.
    static func openedItemID(for scenario: FixtureScenario) -> String? {
        switch scenario {
        case .requestWarning: itemID(N.warning)
        case .requestCritical, .requestCold: itemID(N.critical)
        case .requestMissing: itemID(N.missing)
        case .requestNotice: itemID(N.notice)
        case .requestApproved: itemID(N.approved)
        case .requestBlocked: itemID(N.blocked)
        case .requestLong: itemID(N.long)
        case .requestCommand: itemID(N.command)
        case .requestExpiring: itemID(N.expiring)
        default: nil
        }
    }

    /// The phase a `pair-*` scenario opens the pairing sheet in.
    @MainActor
    static func pairPhase(for scenario: FixtureScenario) -> PairViewModel.Phase? {
        switch scenario {
        case .pairStart: .entering
        case .pairCode: .showingCode("536990")
        case .pairPaired: .paired(studioSender.name)
        case .pairFailed: .failed(PairViewModel.message(for: PairingError.expired))
        default: nil
        }
    }

    // MARK: Item sets

    /// Two waiting requests and one of each final state over today, yesterday and three days ago.
    private static func mixed(now: UInt64) -> [InboxItem] {
        let day: UInt64 = 86_400
        return [
            item(
                N.critical, sender: studioSender, state: .pending, title: "Delete branch fix/x on web-app",
                body: "The agent wants to delete this branch from the remote repository.",
                fields: [("Command", "git push origin --delete fix/x"), ("In", "~/code/web-app")], severity: "critical", auth: "biometric",
                received: now - 28, expires: now + 272),
            item(
                N.warning, sender: ciSender, state: .pending, title: "Deploy relay to dev",
                body: "Publishes the relay build from the main branch to the development account.",
                fields: [("Environment", "dev")], severity: "warning", auth: "unlock",
                received: now - 120, expires: now + 3_480),
            item(
                N.approved, sender: ciSender, state: .approved, title: "Restart the build server",
                body: nil, fields: [("Host", "build-01")], severity: "warning", auth: "unlock",
                received: now - 600, expires: now - 300),
            item(
                N.denied, sender: studioSender, state: .denied, title: "Install a package from a new source",
                body: nil, fields: [("Package", "left-pad")], severity: "warning", auth: "unlock",
                received: now - 1_500, expires: now - 1_200),
            item(
                N.expired, sender: ciSender, state: .expired, title: "Rotate the staging token",
                body: nil, fields: [], severity: "info", auth: "unlock",
                received: now - 7_200, expires: now - 6_900),
            item(
                N.withdrawn, sender: studioSender, state: .withdrawn, title: "Push to main",
                body: nil, fields: [("Branch", "main")], severity: "warning", auth: "unlock",
                received: now - day - 3_600, expires: now - day - 3_300),
            item(
                N.elsewhere, sender: ciSender, state: .answeredElsewhere, title: "Approve the release notes",
                body: nil, fields: [], severity: "info", auth: "unlock",
                received: now - day - 7_200, expires: now - day - 6_900),
            item(
                N.notice, sender: studioSender, state: .notice, title: "Backup finished",
                body: "Last night's backup finished without errors.", fields: [], severity: "info", auth: "none",
                kind: "notice", received: now - 3 * day, expires: now - 3 * day + 3_600),
            blocked(N.blocked, received: now - 3 * day - 1_800, expires: now - 3 * day - 1_500),
        ]
    }

    /// 60 waiting requests and 200 past ones spread over the last 30 days.
    private static func many(now: UInt64) -> [InboxItem] {
        let waiting = (0..<60).map { i -> InboxItem in
            let severity = ["critical", "warning", "info"][i % 3]
            return item(
                N.manyPending + i, sender: i % 2 == 0 ? studioSender : ciSender, state: .pending,
                title: "Approve step \(i + 1) of the nightly run", body: nil, fields: [("Step", "\(i + 1)")],
                severity: severity, auth: severity == "critical" ? "biometric" : "unlock",
                received: now - UInt64(i) * 45, expires: now + 900 + UInt64(i) * 60)
        }
        let states: [CardState] = [.approved, .denied, .expired, .withdrawn, .answeredElsewhere, .notice, .blocked]
        let span: UInt64 = 30 * 86_400
        let past = (0..<200).map { i -> InboxItem in
            let state = states[i % states.count]
            let received = now - 3_600 - UInt64(i) * (span - 3_600) / 199
            let sender = i % 2 == 0 ? studioSender : ciSender
            if state == .blocked { return blocked(N.manyPast + i, received: received, expires: received + 300) }
            let notice = state == .notice
            return item(
                N.manyPast + i, sender: sender, state: state, title: "Earlier request \(i + 1)",
                body: nil, fields: [], severity: "info", auth: notice ? "none" : "unlock",
                kind: notice ? "notice" : "approval", received: received, expires: received + 300)
        }
        return waiting + past
    }

    /// An approval at the card limits: a 140-character title, a 600-character body, a 300-character unbroken field.
    private static func long(now: UInt64) -> InboxItem {
        let title = String(String(repeating: "Rotate the deploy signing credentials for every environment. ", count: 3).prefix(140))
        let body = String(String(repeating: "The agent will replace the signing credentials and restart each service in turn. ", count: 8).prefix(600))
        let path = String(String(repeating: "a1b2c3d4e5", count: 30).prefix(300))
        return item(
            N.long, sender: ciSender, state: .pending, title: title, body: body,
            fields: [("Path", path), ("Agent", "build agent")], severity: "warning", auth: "unlock",
            received: now - 10, expires: now + 1_800)
    }

    /// Words from two speakers, the agent's reason and what its script adds, and the command on a line of its own.
    private static func command(now: UInt64) -> InboxItem {
        let body = """
            Why: The new checkout page passed its tests and is ready to go live.
            Replaces the version that is live now.
            $ cd ~/code/web-app && ./deploy.sh --env production --message "New checkout page"
            """
        return item(
            N.command, sender: studioSender, state: .pending, title: "Deploy web-app to production", body: body,
            fields: [("Folder", "~/code/web-app"), ("Version", "2.4.0")], severity: "critical", auth: "biometric",
            received: now - 6, expires: now + 294)
    }

    /// A five-minute approval that expires `seconds` after launch.
    private static func expiring(now: UInt64, seconds: UInt64) -> InboxItem {
        item(
            N.expiring, sender: studioSender, state: .pending, title: "Approve the migration",
            body: nil, fields: [], severity: "warning", auth: "unlock", received: now + seconds - 300,
            expires: now + seconds)
    }

    // MARK: Building blocks

    private static func requestID(_ n: Int) -> String {
        var bytes = [UInt8](repeating: 0, count: 16)
        bytes[14] = UInt8((n >> 8) & 0xFF)
        bytes[15] = UInt8(n & 0xFF)
        return Base64URL.encode(Data(bytes))
    }

    private static func itemID(_ n: Int) -> String { CardRecord.itemID(hub: hub, inboxID: inboxID, requestID: requestID(n)) }

    private static func item(
        _ n: Int, sender: (id: String, name: String), state: CardState, title: String, body: String?,
        fields: [(String, String)], severity: String, auth: String, kind: String = "approval",
        received: UInt64, expires: UInt64
    ) -> InboxItem {
        var root: [String: Any] = [
            "v": 1, "kind": kind, "request_id": requestID(n), "title": title, "severity": severity,
            "fields": fields.map { ["k": $0.0, "v": $0.1] },
            "actions": kind == "approval"
                ? [
                    ["id": "approve", "label": "Approve", "style": "default"],
                    ["id": "deny", "label": "Deny", "style": "destructive"],
                ] : [],
            "auth": auth, "source": ["sender": sender.name],
            "created_at": received, "expires_at": expires,
        ]
        if let body { root["body"] = body }
        guard let bytes = try? JSONSerialization.data(withJSONObject: root, options: [.sortedKeys]),
            let card = try? Card.parse(bytes)
        else { preconditionFailure("fixture card \(n) does not parse") }
        let record = CardRecord(
            hub: hub, inboxID: inboxID, senderID: sender.id, requestID: requestID(n), cardBytes: bytes,
            state: state, pendingAnswer: nil, receivedAt: received, expiresAt: expires, blockedReason: nil)
        return InboxItem(id: itemID(n), record: record, card: card, senderName: sender.name)
    }

    /// A blocked request keeps no card and no bytes (SPEC: nothing unverified is shown), only a reason code as the
    /// phone stores it.
    private static func blocked(_ n: Int, received: UInt64, expires: UInt64) -> InboxItem {
        let record = CardRecord(
            hub: hub, inboxID: inboxID, senderID: "sender-unknown", requestID: requestID(n), cardBytes: nil,
            state: .blocked, pendingAnswer: nil, receivedAt: received, expiresAt: expires,
            blockedReason: "bad_signature")
        return InboxItem(id: itemID(n), record: record, card: nil, senderName: "Unknown sender")
    }
}
#endif
