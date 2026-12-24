import RipcordKit
import SwiftUI

/// What a route to one request shows right now.
enum RouteResolution: Equatable {
    case found(InboxItem.ID)
    case loading
    case missing

    /// `found` as soon as the inbox holds the item. Otherwise `loading` until a refresh that started after the route
    /// was pushed has finished: before that the inbox may simply not have read the request the notification service
    /// extension stored. Only then is the request `missing`.
    static func resolve(
        id: String, items: [InboxItem], hasLoaded: Bool, isRefreshing: Bool, refreshedSinceRoute: Bool
    ) -> RouteResolution {
        if let item = items.first(where: { $0.id == id }) { return .found(item.id) }
        guard hasLoaded, !isRefreshing, refreshedSinceRoute else { return .loading }
        return .missing
    }
}

/// The destination for an inbox item id. A tapped notification can push the route before the inbox has read the
/// request, so this view first shows what the phone stored (the notification service extension stores each verified
/// push), refreshes the inbox, waits with a visible state while the request is still missing, shows it as soon as it
/// is there and says plainly when it is not.
struct RequestRoute: View {
    let app: AppModel
    let id: String
    let inbox: InboxViewModel
    /// The route has started its one refresh.
    @State private var startedRefresh = false
    /// The route's refresh has finished.
    @State private var refreshedSinceRoute = false
    @Environment(\.dynamicTypeSize) private var typeSize

    init(app: AppModel, id: String, inbox: InboxViewModel) {
        self.app = app
        self.id = id
        self.inbox = inbox
    }

    var body: some View {
        // Read here, in the route's own body, so Observation re-renders it when the items arrive. (A destination
        // closure that looked the item up once stayed blank when the item came after the route.)
        let resolution = RouteResolution.resolve(
            id: id, items: inbox.items, hasLoaded: inbox.hasLoaded, isRefreshing: inbox.isRefreshing,
            refreshedSinceRoute: refreshedSinceRoute)
        // A container, not a `Group`: a group hands its modifiers to whichever view it shows, which would start the
        // task again each time the content switches.
        ZStack {
            switch resolution {
            case .found(let itemID):
                if let item = inbox.items.first(where: { $0.id == itemID }) {
                    RequestDetailView(app: app, item: item, inbox: inbox)
                }
            case .loading: loading
            case .missing: missing
            }
        }
        .task {
            // The stored copy first, without the network: on a weak connection the hubs can take seconds, while the
            // request's time runs down.
            if !inbox.items.contains(where: { $0.id == id }) { await inbox.showStored() }
            await refreshOnce()
        }
        // A refresh already running when the route appeared may have read the inbox before the request was stored:
        // the route's own refresh starts when that one ends.
        .onChange(of: inbox.isRefreshing) { _, running in
            if !running { Task { await refreshOnce() } }
        }
    }

    /// Refreshes the inbox once for this route, as soon as no other refresh is running.
    private func refreshOnce() async {
        guard !startedRefresh, !inbox.isRefreshing else { return }
        startedRefresh = true
        await inbox.refresh()
        refreshedSinceRoute = true
    }

    private var loading: some View {
        VStack(spacing: 12) {
            ProgressView()
            Text("Opening request").font(.body).foregroundStyle(.primary)
        }
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("route-loading")
        .padding(24)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color(.systemGroupedBackground))
        .navigationTitle("Request")
        .navigationBarTitleDisplayMode(.inline)
    }

    /// Centred when it fits; it scrolls at the largest text sizes, where the symbol is dropped so the button stays on
    /// screen.
    private var missing: some View {
        GeometryReader { proxy in
            ScrollView {
                VStack(spacing: 16) {
                    if !typeSize.isAccessibilitySize {
                        Image(systemName: "tray").font(.largeTitle).foregroundStyle(Palette.quiet).accessibilityHidden(true)
                    }
                    Text("This request is no longer here")
                        .font(.title3.weight(.semibold))
                        .multilineTextAlignment(.center)
                    Text("It may have expired or been cleared.")
                        .font(.body)
                        .multilineTextAlignment(.center)
                    Button("Back to inbox") { app.show(itemID: nil) }
                        .buttonStyle(.ripcordProminentCompact)
                        .accessibilityIdentifier("route-back-to-inbox")
                }
                .padding(typeSize.isAccessibilitySize ? 16 : 24)
                .frame(maxWidth: .infinity, minHeight: proxy.size.height)
            }
        }
        .background(Color(.systemGroupedBackground))
        .navigationTitle("Request")
        .navigationBarTitleDisplayMode(.inline)
    }
}
