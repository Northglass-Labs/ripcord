import Foundation
import Observation
import RipcordKit

/// The inbox list: what still needs an answer first, the one that runs out soonest on top, then the history, newest
/// first. It refreshes on demand and polls while the inbox is on screen.
@MainActor @Observable
final class InboxViewModel {
    /// Seconds between polls while the inbox is on screen.
    static let pollInterval: Double = 10

    private(set) var items: [InboxItem] = []
    private(set) var isRefreshing = false
    /// False until the first refresh has finished, so the empty state does not flash before the first load.
    private(set) var hasLoaded = false

    private let load: @Sendable () async -> [InboxItem]
    private let loadStored: (@Sendable () async -> [InboxItem])?
    private let pollInterval: Double
    private let sleep: @Sendable (Double) async throws -> Void
    private let now: @MainActor () -> UInt64
    private let onWaitingCount: @MainActor (Int) -> Void
    /// The refresh passes in flight, so a refresh asked for meanwhile can wait for the pass that follows them.
    @ObservationIgnored private var passes: Task<Void, Never>?
    /// Set when a refresh is asked for while a pass runs: one more pass follows.
    @ObservationIgnored private var passAgain = false
    /// Counts the lists shown, so a stored read never replaces a newer list that a refresh showed meanwhile.
    @ObservationIgnored private var listsShown = 0

    /// `load` refreshes from the hubs; `loadStored` reads what this phone has stored, without the network.
    init(
        load: @escaping @Sendable () async -> [InboxItem], loadStored: (@Sendable () async -> [InboxItem])? = nil,
        items: [InboxItem] = [],
        pollInterval: Double = InboxViewModel.pollInterval,
        sleep: @escaping @Sendable (Double) async throws -> Void = { try await Task.sleep(for: .seconds($0)) },
        now: @escaping @MainActor () -> UInt64 = { UInt64(max(0, Date().timeIntervalSince1970)) },
        onWaitingCount: @escaping @MainActor (Int) -> Void = { _ in }
    ) {
        self.load = load
        self.loadStored = loadStored
        self.items = items
        self.pollInterval = pollInterval
        self.sleep = sleep
        self.now = now
        self.onWaitingCount = onWaitingCount
    }

    /// Cards a person can still act on, the one that runs out first on top (the newer one of two that run out
    /// together). Then those whose answer is on its way to the hub: they need nobody any more.
    var pending: [InboxItem] {
        items.filter { StateWord.isOpen($0.record.state) }.sorted { a, b in
            let (aIsAnswered, bIsAnswered) = (a.record.state == .answering, b.record.state == .answering)
            if aIsAnswered != bIsAnswered { return bIsAnswered }
            if a.record.expiresAt != b.record.expiresAt { return a.record.expiresAt < b.record.expiresAt }
            return (a.record.receivedAt, a.record.requestID) > (b.record.receivedAt, b.record.requestID)
        }
    }

    /// The request to show after the one with `id`: the most urgent one that can still be read and answered.
    func next(after id: String, now: UInt64) -> InboxItem? {
        pending.first { $0.id != id && $0.card != nil && $0.record.isWaitingForAnswer(now: now) }
    }

    /// Everything else; newest first.
    var history: [InboxItem] { items.filter { !StateWord.isOpen($0.record.state) } }

    /// Loads the list and reports how many requests wait for an answer (the app icon badge). A call made while a load
    /// runs is not dropped: one more pass follows the current one (several such calls share it), and the call returns
    /// when that pass has finished, so the list and the count it leaves were read after the call. The passes run in
    /// their own task, so a pull-to-refresh that SwiftUI cancels does not cancel the hub calls halfway.
    func refresh() async {
        if let passes {
            passAgain = true
            await passes.value
            return
        }
        let passes = Task { await runPasses() }
        self.passes = passes
        await passes.value
    }

    private func runPasses() async {
        isRefreshing = true
        repeat {
            passAgain = false
            let load = load
            show(await load())
            hasLoaded = true
            let moment = now()
            onWaitingCount(items.filter { $0.record.isWaitingForAnswer(now: moment) }.count)
        } while passAgain
        isRefreshing = false
        passes = nil
    }

    /// Shows what this phone has stored, without the network: the notification service extension stores each
    /// verified push as it arrives, so a tapped request is on screen at once while `refresh` asks the hubs. It never
    /// replaces a list that a refresh showed while it read, and it leaves `hasLoaded` alone: an empty archive is no
    /// proof that the hubs have nothing.
    func showStored() async {
        guard let loadStored else { return }
        let shownBefore = listsShown
        let stored = await loadStored()
        guard listsShown == shownBefore else { return }
        show(stored)
    }

    private func show(_ loaded: [InboxItem]) {
        items = loaded.sorted { ($0.record.receivedAt, $0.record.requestID) > ($1.record.receivedAt, $1.record.requestID) }
        listsShown += 1
    }

    /// Shows what this phone has stored if nothing is on screen yet, because the hubs can take a while to answer. Then
    /// refreshes now and every `pollInterval` seconds until the surrounding task is cancelled (the inbox disappears or
    /// the app leaves the foreground).
    func poll() async {
        if items.isEmpty { await showStored() }
        while !Task.isCancelled {
            await refresh()
            do { try await sleep(pollInterval) } catch { return }
        }
    }
}
