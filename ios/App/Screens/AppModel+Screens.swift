import Foundation
import RipcordKit
import UIKit

/// Builds each screen's view model from the app's `PhoneContext`. Without a context (a build with no relay or
/// no storage) every list is empty and every change fails closed.
extension AppModel {
    func makeInboxViewModel() -> InboxViewModel {
        #if DEBUG
            // Preloaded, so a request opened through `route` finds its item on the first frame. `request-cold` is the
            // exception: like a notification tap on a cold launch, it starts with nothing loaded and each load takes
            // 1.5 s. `-RipcordColdDelayMs <n>` stretches that so the gallery can audit the waiting state, and
            // `-RipcordColdStored YES` has the request already stored, as the notification service extension leaves it.
            if let store = fixtureStore {
                if fixture == .requestCold {
                    let set = UserDefaults.standard.integer(forKey: "RipcordColdDelayMs")
                    let delay = set > 0 ? set : 1_500
                    var loadStored: (@Sendable () async -> [InboxItem])?
                    if UserDefaults.standard.bool(forKey: "RipcordColdStored") { loadStored = { await store.items } }
                    return InboxViewModel(
                        load: {
                            try? await Task.sleep(for: .milliseconds(delay))
                            return await store.items
                        },
                        loadStored: loadStored)
                }
                return InboxViewModel(load: { await store.items }, loadStored: { await store.items }, items: store.items)
            }
        #endif
        let inbox = inbox
        let archive = context?.archive
        return InboxViewModel(
            load: { await inbox?.refresh() ?? [] },
            loadStored: { await inbox?.stored() ?? [] },
            onWaitingCount: { count in
                Task {
                    await AppBadge.set(count)
                    if let archive { await NotificationTray.tidy(archive, now: UInt64(Date().timeIntervalSince1970)) }
                }
            })
    }

    func makeRequestViewModel(_ item: InboxItem, tasks: BackgroundTasking = UIApplication.shared) -> RequestViewModel {
        #if DEBUG
            if let store = fixtureStore {
                return RequestViewModel(
                    item: item, now: { UInt64(Date().timeIntervalSince1970) },
                    answer: { item, action, _ in await store.answer(item, action: action) },
                    biometry: self.fixtureBiometry ?? .current())
            }
        #endif
        let answering = answering
        let archive = context?.archive
        return RequestViewModel(
            item: item, now: { UInt64(Date().timeIntervalSince1970) },
            // With background time, as from the lock screen: many people lock the phone as soon as they have tapped.
            answer: { @MainActor item, action, now in
                await NotificationActions.answerInBackground(
                    item, action: action, now: now, tasks: tasks,
                    answer: { item, action, now in
                        guard let answering else { return .failed("unavailable") }
                        // The screen says how the answer ends, as long as someone can see it. For anyone else a
                        // notification says what is not as they left it.
                        return await AnswerNotice.reporting(
                            item.record, title: item.card.map(NotificationOpener.title) ?? "A request", action: action,
                            archive: archive, confirms: false,
                            place: { self.place(of: item.id, in: UIApplication.shared.applicationState) }
                        ) { await answering.answer(item, action: action, now: now) }
                    },
                    waitingCount: { try? archive?.waitingCount(now: UInt64(Date().timeIntervalSince1970)) },
                    setBadge: AppBadge.set)
            })
    }

    /// What a person can see of a request while the app is in `state`. Face ID makes the app inactive, and its screen is
    /// still in sight then.
    func place(of itemID: String, in state: UIApplication.State) -> AnswerNotice.Place {
        if state == .background { return .away }
        return route.last == itemID ? .request : .elsewhere
    }

    func makePairViewModel() -> PairViewModel {
        #if DEBUG
            if let store = fixtureStore, let scenario = fixture {
                return PairViewModel(
                    deviceName: store.state.deviceName, prepare: { true },
                    saveDeviceName: { store.state.deviceName = $0 },
                    makeSession: { _ in UnavailablePairing() },
                    initialPhase: Fixtures.pairPhase(for: scenario) ?? .entering)
            }
        #endif
        let context = context
        let name = (try? context?.state.load().deviceName) ?? "iPhone"
        return PairViewModel(
            deviceName: name,
            prepare: { [self] in await prepareForPairing() },
            saveDeviceName: { name in
                guard let context else { return }
                var state = try context.state.load()
                state.deviceName = name
                try context.state.save(state)
            },
            makeSession: { invite in
                guard let context else { return UnavailablePairing() }
                return PairingSession(invite: invite, context: context)
            })
    }

    func makeSettingsViewModel() -> SettingsViewModel {
        #if DEBUG
            if let store = fixtureStore {
                return SettingsViewModel(
                    loadState: { store.state }, saveDeviceName: { store.state.deviceName = $0 },
                    removeSender: { try store.remove($0) }, leaveHub: { store.leave($0) },
                    clearHistory: { store.clearHistory() })
            }
        #endif
        let context = context
        let answering = answering
        return SettingsViewModel(
            loadState: { try context?.state.load() ?? AppState() },
            saveDeviceName: { name in
                guard let context else { return }
                var state = try context.state.load()
                state.deviceName = name
                try context.state.save(state)
            },
            removeSender: { sender in try await answering?.removeSender(sender) },
            leaveHub: { hub in try await answering?.leaveHub(hub) },
            clearHistory: { try context?.archive.clear(now: UInt64(Date().timeIntervalSince1970)) })
    }

    /// Posts every signed answer that has not reached the hub. Runs while the app is in the foreground; leaving
    /// the foreground cancels it, and the records stay for the next foreground.
    func resumePending() async {
        await answering?.resumePending(now: UInt64(Date().timeIntervalSince1970))
    }
}
