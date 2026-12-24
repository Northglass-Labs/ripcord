import RipcordKit
import SwiftUI

struct SettingsView: View {
    let app: AppModel
    @State private var model: SettingsViewModel
    @State private var hubToLeave: HubRecord?
    @State private var confirmClear = false
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.scenePhase) private var scenePhase
    @ScaledMetric(relativeTo: .body) private var symbolWidth: CGFloat = 24
    @AppStorage(Appearance.key) private var appearance = Appearance.system

    init(app: AppModel) {
        self.app = app
        _model = State(initialValue: app.makeSettingsViewModel())
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 24) {
                thisPhone
                appearanceChoice
                pairedComputers
                notifications
                security
                history
                SettingsGroup {
                    NavigationLink {
                        AboutView()
                    } label: {
                        HStack { Text("About"); Spacer(); RowChevron() }.fullWidthTap()
                    }
                    .buttonStyle(.plain)
                    .settingsRow()
                    .accessibilityIdentifier("about-link")
                }
            }
            .padding(16)
        }
        .background(Color(.systemGroupedBackground))
        .navigationTitle("Settings")
        .navigationBarTitleDisplayMode(.inline)
        // The inbox builds this screen long before it opens, so what it shows is read again each time it does. Without
        // that, leaving it would also write an old name over a newer one.
        .onAppear { model.reload() }
        .onDisappear { model.saveName() }
        .task { await app.refreshNotificationStatus() }
        .onChange(of: scenePhase) { _, phase in
            // Back from the system's Settings: read the setting again.
            if phase == .active { Task { await app.refreshNotificationStatus() } }
        }
        .confirmationDialog(
            "Leave this hub?", isPresented: Binding(get: { hubToLeave != nil }, set: { if !$0 { hubToLeave = nil } }),
            titleVisibility: .visible, presenting: hubToLeave
        ) { hub in
            Button("Leave this hub", role: .destructive) { Task { await model.leave(hub) } }
        } message: { _ in
            Text("This iPhone's inbox on the hub is deleted, along with its senders and stored requests here.")
        }
        .confirmationDialog("Clear history?", isPresented: $confirmClear, titleVisibility: .visible) {
            Button("Clear history", role: .destructive) { model.clearHistory() }
        } message: {
            Text("Answered, withdrawn and expired requests and notices are removed from this iPhone. Requests you can still answer, and answers still being sent, are kept.")
        }
        .alert(
            "Something went wrong", isPresented: Binding(get: { model.errorMessage != nil }, set: { if !$0 { model.errorMessage = nil } })
        ) {
            Button("OK") { model.errorMessage = nil }
        } message: {
            Text(model.errorMessage ?? "")
        }
    }

    // MARK: Sections

    private var thisPhone: some View {
        SettingsGroup(
            header: "This iPhone", footer: "Tap to change it. Computers you pair from now on show this name."
        ) {
            DeviceNameField(name: $model.deviceName, identifier: "device-name-field") { model.saveName() }
        }
    }

    private var appearanceChoice: some View {
        SettingsGroup(header: "Appearance") {
            ForEach(Appearance.allCases, id: \.self) { choice in
                if choice != Appearance.allCases.first { RowDivider() }
                Button { appearance = choice } label: {
                    HStack {
                        Label {
                            Text(choice.word)
                        } icon: {
                            // The three symbols differ in width; the words under each other must not.
                            Image(systemName: choice.symbol).frame(width: symbolWidth)
                        }
                        Spacer()
                        if choice == appearance {
                            Image(systemName: "checkmark").fontWeight(.semibold).foregroundStyle(Color.accentColor)
                                .accessibilityHidden(true)
                        }
                    }
                    .fullWidthTap()
                }
                .buttonStyle(.plain)
                .settingsRow()
                .accessibilityAddTraits(choice == appearance ? .isSelected : [])
                .accessibilityIdentifier("appearance-\(choice.rawValue)")
            }
        }
    }

    @ViewBuilder private var pairedComputers: some View {
        if model.state.hubs.isEmpty {
            SettingsGroup(header: "Paired computers") {
                Text("Nothing is paired yet.").foregroundStyle(Palette.quiet).settingsRow()
            }
        }
        ForEach(model.state.hubs, id: \.inboxID) { hub in
            SettingsGroup(
                header: model.state.hubs.count == 1 ? "Paired computers" : "Paired on \(SettingsViewModel.host(of: hub))",
                footer: "Removing a computer or leaving a hub stops its requests from reaching this iPhone."
            ) {
                ForEach(model.senders(of: hub), id: \.senderID) { sender in
                    NavigationLink {
                        PairedComputerView(model: model, sender: sender)
                    } label: {
                        HStack {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(verbatim: sender.name)
                                Text(verbatim: SettingsViewModel.host(of: hub)).exact()
                                    .font(.footnote).foregroundStyle(Palette.quiet)
                            }
                            Spacer()
                            RowChevron()
                        }
                        .fullWidthTap()
                    }
                    .buttonStyle(.plain)
                    .settingsRow()
                    .accessibilityIdentifier("paired-computer-\(sender.senderID)")
                    RowDivider()
                }
                Button { hubToLeave = hub } label: { destructiveLabel("Leave this hub") }
                    .buttonStyle(.plain)
                    .settingsRow()
                    .accessibilityIdentifier("leave-hub")
            }
        }
    }

    private var notifications: some View {
        SettingsGroup(header: "Notifications", footer: notificationsFooter) {
            let layout = typeSize.isAccessibilitySize
                ? AnyLayout(VStackLayout(alignment: .leading, spacing: 4))
                : AnyLayout(HStackLayout(alignment: .firstTextBaseline))
            layout {
                Text("Notifications")
                if !typeSize.isAccessibilitySize { Spacer() }
                Text(verbatim: model.notificationWord(app.notificationStatus)).foregroundStyle(Palette.quiet)
            }
            .settingsRow()
            .accessibilityElement(children: .combine)
            .accessibilityIdentifier("settings-notifications")
            switch app.notificationStatus {
            case .off:
                openNotificationSettings
            case .notAsked:
                RowDivider()
                Button { Task { _ = await app.requestNotifications() } } label: {
                    Text("Allow").foregroundStyle(Color.accentColor).fullWidthTap()
                }
                .buttonStyle(.plain)
                .settingsRow()
                .accessibilityIdentifier("settings-allow-notifications")
            case .allowed:
                ForEach(app.notificationGaps, id: \.self) { gap in
                    RowDivider()
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(Palette.amber)
                            .accessibilityHidden(true)
                        Text(gap.text).fixedSize(horizontal: false, vertical: true)
                    }
                    .font(.subheadline)
                    .settingsRow()
                    .accessibilityElement(children: .combine)
                    .accessibilityIdentifier("notification-gap-\(gap.rawValue)")
                }
                if !app.notificationGaps.isEmpty { openNotificationSettings }
            }
        }
    }

    private var notificationsFooter: String? {
        switch app.notificationStatus {
        case .off: "Notifications are off, so requests won't reach your lock screen."
        case .allowed where app.notificationGaps.isEmpty:
            "A Focus such as Do Not Disturb lets approvals through only if it allows Ripcord or Time Sensitive notifications."
        case .allowed, .notAsked: nil
        }
    }

    /// Straight to Ripcord's own notification settings.
    @ViewBuilder private var openNotificationSettings: some View {
        RowDivider()
        Button {
            if let url = URL(string: UIApplication.openNotificationSettingsURLString) { UIApplication.shared.open(url) }
        } label: { Text("Open Settings").foregroundStyle(Color.accentColor).fullWidthTap() }
            .buttonStyle(.plain)
            .settingsRow()
            .accessibilityIdentifier("settings-open-notification-settings")
    }

    private var security: some View {
        SettingsGroup(header: "Security") {
            Label(SettingsViewModel.keySummary, systemImage: SettingsViewModel.usesSecureEnclave ? "lock.shield" : "key")
                .settingsRow()
                .accessibilityIdentifier("security-keys")
            RowDivider()
            Label(SettingsViewModel.hubSummary, systemImage: "eye.slash").settingsRow()
            RowDivider()
            NavigationLink {
                SecurityExplainerView()
            } label: {
                HStack { Text("How Ripcord protects you"); Spacer(); RowChevron() }.fullWidthTap()
            }
            .buttonStyle(.plain)
            .settingsRow()
            .accessibilityIdentifier("security-explainer-link")
        }
    }

    private var history: some View {
        SettingsGroup(footer: "Removes past and blocked requests and notices from this iPhone. Requests you can still answer, answers still being sent and pairings stay.") {
            Button { confirmClear = true } label: { destructiveLabel("Clear history") }
                .buttonStyle(.plain)
                .settingsRow()
                .accessibilityIdentifier("clear-history")
        }
    }

    /// A destructive row label in the Deny red, which reaches AA on the grouped background (the system red does not).
    private func destructiveLabel(_ title: String) -> some View {
        Text(title).foregroundStyle(Palette.deny).fullWidthTap()
    }
}
