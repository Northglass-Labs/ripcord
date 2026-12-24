import RipcordSample
import SwiftUI

/// What a new person sees once: what Ripcord is, why it wants notifications, and a first computer to pair.
/// Each page can be skipped; the last one (or `Later`) finishes the first run.
struct FirstRunView: View {
    let app: AppModel
    let onFinish: () -> Void

    private enum Page { case welcome, notifications, pair }

    @State private var page = Page.welcome
    @State private var showPair = false
    @State private var showSample = false
    @State private var asking = false
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @ScaledMetric(relativeTo: .body) private var iconWidth: CGFloat = 32

    var body: some View {
        ZStack {
            switch page {
            case .welcome: welcome
            case .notifications: notifications
            case .pair: pair
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color(.systemGroupedBackground))
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.2), value: page)
        .sheet(isPresented: $showPair, onDismiss: { if app.hasPairings { onFinish() } }) {
            PairView(app: app, scansAtOnce: true)
        }
        // Closing the sample returns to the pairing page: the first run goes on.
        .sheet(isPresented: $showSample) { SampleRequestView { showSample = false } }
    }

    // MARK: Pages

    private var welcome: some View {
        pageLayout {
            VStack(spacing: 12) {
                MarkPlate(size: dynamicTypeSize.isAccessibilitySize ? 80 : 120)
                Text("Ripcord").font(.largeTitle.weight(.semibold)).accessibilityAddTraits(.isHeader)
                Text("Approvals you sign on this iPhone.")
                    .font(.title3)
                    .foregroundStyle(Palette.quiet)
                    .multilineTextAlignment(.center)
            }
            .frame(maxWidth: .infinity)
            VStack(alignment: .leading, spacing: 20) {
                row("terminal", "Requests from your agents", "Scripts and agents on your computers ask before they act.")
                row(
                    biometrySymbol, "You approve or deny", FirstRun.answerDetail(for: BiometryKind.current()))
                row(
                    "lock.shield", "Private by design",
                    "Requests are end-to-end encrypted. The servers that carry them can't read them or answer for you.")
            }
        } actions: {
            Button("Continue") { page = .notifications }
                .buttonStyle(.ripcordProminent)
                .accessibilityIdentifier("first-run-continue")
        }
    }

    private var notifications: some View {
        pageLayout {
            heading("bell.badge", "Get requests on your lock screen")
            Text(
                "Allow notifications and Ripcord tells you when an agent is waiting for an answer, even while your iPhone is locked. You can change this later in Settings."
            )
            .font(.body)
        } actions: {
            Button("Allow notifications") {
                Task {
                    asking = true
                    _ = await app.requestNotifications()
                    asking = false
                    page = .pair
                }
            }
            .buttonStyle(.ripcordProminent)
            .disabled(asking)
            .accessibilityIdentifier("first-run-allow")
            skip("Not now", id: "first-run-not-now") { page = .pair }
        }
    }

    private var pair: some View {
        pageLayout {
            heading("desktopcomputer", "Pair your first computer")
            ComputerSteps()
        } actions: {
            Button { showPair = true } label: { Label("Scan the code", systemImage: "qrcode.viewfinder") }
                .buttonStyle(.ripcordProminent)
                .disabled(!app.canPair)
                .accessibilityIdentifier("first-run-scan")
            skip(SampleCopy.entry, id: "first-run-sample") { showSample = true }
            skip("Later", id: "first-run-later") { onFinish() }
        }
    }

    // MARK: Parts

    /// Scrolling content with the actions pinned below it. At an accessibility text size the buttons would fill the
    /// screen, so they scroll with the content instead.
    @ViewBuilder
    private func pageLayout<Content: View, Actions: View>(
        @ViewBuilder content: () -> Content, @ViewBuilder actions: () -> Actions
    ) -> some View {
        if dynamicTypeSize.isAccessibilitySize {
            ScrollView {
                VStack(alignment: .leading, spacing: 24) {
                    content()
                    VStack(spacing: 12) { actions() }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(24)
            }
        } else {
            ScrollView {
                VStack(alignment: .leading, spacing: 24) { content() }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 24)
                    .padding(.top, 32)
                    .padding(.bottom, 16)
            }
            .safeAreaInset(edge: .bottom) {
                VStack(spacing: 12) { actions() }
                    .padding(.horizontal, 24)
                    .padding(.vertical, 16)
                    .frame(maxWidth: .infinity)
                    .background(Color(.systemGroupedBackground))
            }
        }
    }

    private func heading(_ symbol: String, _ title: String) -> some View {
        VStack(alignment: .leading, spacing: 16) {
            Image(systemName: symbol)
                .font(.system(size: 44))
                .foregroundStyle(Color.accentColor)
                .accessibilityHidden(true)
            Text(title).font(.title.weight(.semibold)).accessibilityAddTraits(.isHeader)
        }
    }

    private func row(_ symbol: String, _ title: String, _ detail: String) -> some View {
        HStack(alignment: .top, spacing: 16) {
            Image(systemName: symbol)
                .font(.title2)
                .foregroundStyle(Color.accentColor)
                .frame(width: iconWidth)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 4) {
                Text(title).font(.headline)
                Text(detail).font(.body).foregroundStyle(Palette.quiet)
            }
        }
        .accessibilityElement(children: .combine)
    }

    private func skip(_ title: String, id: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.headline)
                .foregroundStyle(Color.primary)
                .frame(maxWidth: .infinity, minHeight: 28)
                .padding(.vertical, 12)
                .overlay(
                    RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(Palette.quiet, lineWidth: 1)
                )
                .contentShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier(id)
    }

    private var biometrySymbol: String {
        switch BiometryKind.current() {
        case .faceID: "faceid"
        case .touchID: "touchid"
        case .opticID: "opticid"
        case .none: "lock.open"
        }
    }
}
