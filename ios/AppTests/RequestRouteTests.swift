import RipcordKit
import Testing

@testable import Ripcord

@MainActor
struct RequestRouteTests {
    private let item = Fixtures.items(for: .inboxMixed, now: 1_800_000_000)[0]

    @Test func found_when_the_item_is_loaded() {
        let result = RouteResolution.resolve(
            id: item.id, items: [item], hasLoaded: true, isRefreshing: false, refreshedSinceRoute: true)
        #expect(result == .found(item.id))
        // Even before any refresh: an item already there is shown at once.
        let early = RouteResolution.resolve(
            id: item.id, items: [item], hasLoaded: false, isRefreshing: true, refreshedSinceRoute: false)
        #expect(early == .found(item.id))
    }

    @Test func loading_before_the_first_load() {
        let result = RouteResolution.resolve(
            id: item.id, items: [], hasLoaded: false, isRefreshing: false, refreshedSinceRoute: false)
        #expect(result == .loading)
    }

    @Test func loading_while_a_refresh_triggered_by_the_route_runs() {
        let result = RouteResolution.resolve(
            id: item.id, items: [], hasLoaded: true, isRefreshing: true, refreshedSinceRoute: false)
        #expect(result == .loading)
        // A loaded inbox that the route has not refreshed yet is not proof of absence either.
        let notYet = RouteResolution.resolve(
            id: item.id, items: [], hasLoaded: true, isRefreshing: false, refreshedSinceRoute: false)
        #expect(notYet == .loading)
    }

    @Test func missing_only_after_a_refresh_that_did_not_find_it() {
        let result = RouteResolution.resolve(
            id: item.id, items: [], hasLoaded: true, isRefreshing: false, refreshedSinceRoute: true)
        #expect(result == .missing)
    }
}
