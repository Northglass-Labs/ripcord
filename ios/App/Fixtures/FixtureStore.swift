#if DEBUG
import Foundation
import RipcordCore
import RipcordKit

/// The fixture model's stand-in for the archive, the state file and `Answering`: in memory, so a scenario never
/// touches the disk, the Keychain or the network.
@MainActor
final class FixtureStore {
    private(set) var items: [InboxItem]
    var state: AppState
    private let now: () -> UInt64
    /// `-RipcordFixtureFail remove`: removing a sender fails, as when the hub cannot be reached.
    var failsRemove = ProcessInfo.processInfo.arguments.joined(separator: " ").contains("-RipcordFixtureFail remove")

    /// `-RipcordFixtureFail answer`: an answer fails before anything is signed, as when Face ID is cancelled.
    var failsAnswer = ProcessInfo.processInfo.arguments.joined(separator: " ").contains("-RipcordFixtureFail answer")
    /// `-RipcordFixtureFail hub`: the hub refuses the first try of a signed and stored answer, and takes the next one.
    var refusesAnswer = ProcessInfo.processInfo.arguments.joined(separator: " ").contains("-RipcordFixtureFail hub")
    /// `-RipcordAnswerSeconds <n>`: how long the hub takes to confirm an answer that is signed and stored.
    var answerSeconds = UserDefaults.standard.integer(forKey: "RipcordAnswerSeconds")

    struct Unreachable: Error {}

    /// `-RipcordExpiringSeconds <n>` widens `request-expiring`'s window from 4 seconds (the gallery uses 45).
    /// `unreadableCard` (`-RipcordFixtureFail card`) drops the opened request's parsed card, as when a stored card no
    /// longer reads after an update.
    init(
        scenario: FixtureScenario, now: @escaping () -> UInt64,
        unreadableCard: Bool = ProcessInfo.processInfo.arguments.joined(separator: " ").contains("-RipcordFixtureFail card")
    ) {
        self.now = now
        let window = UserDefaults.standard.integer(forKey: "RipcordExpiringSeconds")
        var items = Fixtures.items(for: scenario, now: now(), expiringSeconds: window > 0 ? UInt64(window) : 4)
        if unreadableCard, let opened = Fixtures.openedItemID(for: scenario) {
            items = items.map { $0.id == opened ? InboxItem(id: $0.id, record: $0.record, card: nil, senderName: $0.senderName) : $0 }
        }
        self.items = items
        state = Fixtures.state(for: scenario)
    }

    /// After 0.3 s the record becomes approved or denied and the answer is sent; past the expiry nothing is sent.
    func answer(_ item: InboxItem, action: String) async -> AnswerOutcome {
        try? await Task.sleep(for: .milliseconds(300))
        if failsAnswer { return .failed("signing") }
        guard now() <= item.record.expiresAt else {
            replace(item.id, state: .expired)
            return .expired
        }
        if answerSeconds > 0 || refusesAnswer {
            // Signed and stored, and the hub has not confirmed it yet: what `Answering` leaves in the archive.
            replace(item.id, state: .answering, answer: DecisionWire(actionID: action, decidedAt: now(), key: .std, sigD: "fixture").json())
            try? await Task.sleep(for: .seconds(answerSeconds))
        }
        if refusesAnswer {
            refusesAnswer = false
            return .failed("unauthorized")
        }
        replace(item.id, state: action == "approve" ? .approved : .denied)
        return .sent
    }

    /// Keeps what `CardArchive.clear(now:)` keeps: a request still waiting for a person, or being answered.
    func clearHistory() {
        let now = now()
        items.removeAll { item in
            let record = item.record
            return !(record.state == .answering || (record.state == .pending && now <= record.expiresAt))
        }
    }

    /// Drops the sender and withdraws its open requests.
    func remove(_ sender: SenderRecord) throws {
        if failsRemove { throw Unreachable() }
        state.senders.removeAll { sameSender($0, sender) }
        items = items.map { item in
            guard item.record.senderID == sender.senderID, item.record.hub == sender.hub,
                item.record.inboxID == sender.inboxID, StateWord.isOpen(item.record.state)
            else { return item }
            return with(item, state: .withdrawn)
        }
    }

    /// Drops the hub, its senders and its requests.
    func leave(_ hub: HubRecord) {
        state.hubs.removeAll { $0.hub == hub.hub && $0.inboxID == hub.inboxID }
        state.senders.removeAll { $0.hub == hub.hub && $0.inboxID == hub.inboxID }
        items.removeAll { $0.record.hub == hub.hub && $0.record.inboxID == hub.inboxID }
    }

    private func sameSender(_ a: SenderRecord, _ b: SenderRecord) -> Bool {
        a.hub == b.hub && a.inboxID == b.inboxID && a.senderID == b.senderID
    }

    private func replace(_ id: String, state newState: CardState, answer: Data? = nil) {
        items = items.map { $0.id == id ? with($0, state: newState, answer: answer) : $0 }
    }

    private func with(_ item: InboxItem, state newState: CardState, answer: Data? = nil) -> InboxItem {
        var record = item.record
        record.state = newState
        record.pendingAnswer = answer
        return InboxItem(id: item.id, record: record, card: item.card, senderName: item.senderName)
    }
}
#endif
