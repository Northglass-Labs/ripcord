import SwiftUI
import RipcordKit
import RipcordSample

struct InboxView: View {
    let app: AppModel
    @State private var model: InboxViewModel
    @State private var showPair = false
    @State private var showSample = false
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.openURL) private var openURL
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    init(app: AppModel) {
        self.app = app
        _model = State(initialValue: app.makeInboxViewModel())
        #if DEBUG
            _showPair = State(initialValue: app.fixtureOpensPairing)
        #endif
    }

    var body: some View {
        List {
            if let problem = app.problem {
                Section { InboxBanner(text: problem).accessibilityIdentifier("problem") }
            }
            if model.items.isEmpty {
                if model.hasLoaded || !app.canPair {
                    EmptyInbox(isPaired: app.hasPairings, canPair: app.canPair, onPair: { showPair = true }, onSample: { showSample = true })
                } else {
                    Section { ForEach(0..<3, id: \.self) { _ in placeholderRow } }
                }
            } else {
                if !model.pending.isEmpty {
                    Section {
                        ForEach(model.pending) { item in
                            link(item) { WaitingCard(item: item) }
                        }
                    } header: {
                        sectionHeader("Waiting for you")
                    }
                }
                let groups = HistoryGroups.group(model.history, now: .now, calendar: .current)
                ForEach(Array(groups.enumerated()), id: \.element.title) { index, group in
                    Section {
                        ForEach(group.items) { item in link(item) { HistoryRow(item: item) } }
                    } header: {
                        sectionHeader(group.title)
                            .accessibilityIdentifier(index == groups.count - 1 ? "inbox-group-last" : "inbox-group-\(index)")
                    }
                }
            }
        }
        .accessibilityIdentifier("inbox-list")
        // A request that is answered, or that arrives, moves to its place, so the eye can follow it.
        .animation(reduceMotion ? nil : Motion.change, value: (model.pending + model.history).map(\.id))
        // Pinned above the list: as the list's first section it pushes the history headers down to where the
        // accessibility audit fails them for Dynamic Type. Its strip takes the list's own background and stops at the
        // safe area, so the large title above it stays uncovered.
        .safeAreaInset(edge: .top, spacing: 0) {
            if app.notificationStatus == .off {
                notificationsOffNotice
                    .warningCard()
                    .padding(.horizontal, 16)
                    .padding(.bottom, 8)
                    .background(Color(uiColor: .systemGroupedBackground), ignoresSafeAreaEdges: [])
            }
        }
        .navigationTitle("Ripcord")
        .refreshable { await model.refresh() }
        .toolbar {
            ToolbarItem(placement: .topBarLeading) {
                NavigationLink {
                    SettingsView(app: app)
                } label: {
                    Image(systemName: "gearshape")
                }
                .accessibilityLabel("Settings")
                .accessibilityIdentifier("settings-button")
            }
            ToolbarItem(placement: .topBarTrailing) {
                Button {
                    showPair = true
                } label: {
                    Image(systemName: "plus")
                }
                .disabled(!app.canPair)
                .accessibilityLabel("Pair a computer")
                .accessibilityIdentifier("pair-toolbar-button")
            }
        }
        .sheet(isPresented: $showPair) { PairView(app: app) }
        .sheet(isPresented: $showSample) { SampleRequestView { showSample = false } }
        // Polls while the inbox is on screen and the app is in the foreground: the task is cancelled when the
        // inbox disappears or the app leaves the foreground, and starts again with a refresh when it returns.
        .task(id: scenePhase) {
            if scenePhase == .active {
                await app.refreshNotificationStatus()
                await model.poll()
            }
        }
        .navigationDestination(for: String.self) { id in
            // Its own identity: when a tapped notification or `Also waiting` replaces the open request, SwiftUI would
            // otherwise keep the state, and so the content, of the one before.
            RequestRoute(app: app, id: id, inbox: model).id(id)
        }
    }

    private func link<Content: View>(_ item: InboxItem, @ViewBuilder content: () -> Content) -> some View {
        NavigationLink(value: item.id, label: content)
            .accessibilityIdentifier("inbox-row-\(item.record.requestID)")
    }

    /// Headers use the primary label colour: the system's grey does not reach AA on the grouped background.
    private func sectionHeader(_ title: String) -> some View {
        Text(title).font(.subheadline.weight(.semibold)).foregroundStyle(Color(uiColor: .label)).textCase(nil)
    }

    private var notificationsOffNotice: some View {
        InboxBanner(
            // Pinned, so at the largest text sizes the short form keeps the list on screen.
            text: typeSize.isAccessibilitySize ? "Notifications are off." : "Notifications are off, so requests won't reach your lock screen.",
            action: ("Turn on", openNotificationSettings)
        )
        .accessibilityIdentifier("notifications-off-banner")
    }

    /// A grey row shown until the first load finishes.
    private var placeholderRow: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Placeholder badge").font(.subheadline)
            Text("Placeholder request title text").font(.headline)
            Text("sender · time").font(.subheadline)
        }
        .redacted(reason: .placeholder)
        .accessibilityHidden(true)
    }

    private func openNotificationSettings() {
        if let url = URL(string: UIApplication.openNotificationSettingsURLString) { openURL(url) }
    }
}
