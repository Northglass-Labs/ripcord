import RipcordSample
import SwiftUI

/// The labelled sample request (ADR-009): a request built into the app that signs and sends nothing. It takes only the
/// sample and a close action, and holds no model, store, client or notification type: the module it imports depends on
/// nothing, and a test checks this file's imports and words.
struct SampleRequestView: View {
    let sample: SampleRequest
    let onClose: () -> Void
    @State private var session = SampleSession()
    @State private var openedAt = UInt64(max(0, Date().timeIntervalSince1970))
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    init(sample: SampleRequest = .deploy, onClose: @escaping () -> Void) {
        self.sample = sample
        self.onClose = onClose
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                ScrollView { content.padding(16) }
                bottom
                    // Measured before the page, which scrolls, as on the real request's screen.
                    .layoutPriority(1)
            }
            .background(Color(.systemGroupedBackground))
            .navigationTitle("Sample request")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    // An icon like the pairing sheet's: the accent-orange word fails the contrast audit on the bar.
                    Button(action: onClose) { Image(systemName: "xmark") }
                        .accessibilityLabel("Close")
                        .accessibilityIdentifier("sample-close")
                }
            }
            .safeAreaInset(edge: .top, spacing: 0) { banner }
            .animation(reduceMotion ? nil : .easeInOut(duration: 0.2), value: session)
        }
    }

    /// Pinned at the top, so nothing below can be mistaken for a real request.
    private var banner: some View {
        Label {
            Text(SampleCopy.banner).font(.subheadline.weight(.semibold)).foregroundStyle(.primary)
                .fixedSize(horizontal: false, vertical: true)
        } icon: {
            Image(systemName: "rectangle.dashed").foregroundStyle(Palette.quiet)
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .padding(.horizontal, 16)
        .padding(.bottom, 8)
        .background(Color(.systemGroupedBackground))
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("sample-banner")
    }

    private var content: some View {
        VStack(alignment: .leading, spacing: 16) {
            RequestHeader(
                meaning: .sample, title: sample.title, sender: sample.sender, receivedAt: openedAt, expiresAt: nil,
                identifier: "sample-badge")
            Text(verbatim: sample.body).font(.body).fixedSize(horizontal: false, vertical: true)
            FieldsCard(rows: sample.fields.map { (key: $0.key, value: $0.value) })
            Text(SampleCopy.unsignedLine)
                .font(.footnote).foregroundStyle(Palette.quiet)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
                .accessibilityIdentifier("sample-unsigned-line")
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    /// The decision bar until the first answer, then the outcome in its place. On the smallest iPhone the largest text
    /// needs more room than there is, so the outcome scrolls there.
    private var bottom: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let text = session.outcomeText {
                ScrollIfNeeded {
                    OutcomeLine(meaning: .sample, text: text, identifier: "sample-outcome", capsLines: false)
                }
            } else {
                SampleDecisionBar { session.answer($0) }
            }
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color(.systemBackground))
        .overlay(alignment: .top) { Divider() }
    }
}

/// Deny then Approve, looking like the real decision bar (which is built on the model that signs, so it is not shared).
private struct SampleDecisionBar: View {
    @Environment(\.dynamicTypeSize) private var typeSize
    let answer: (SampleAnswer) -> Void

    var body: some View {
        if typeSize.isAccessibilitySize {
            VStack(spacing: 12) {
                approve
                deny
            }
        } else {
            HStack(spacing: 12) {
                deny
                approve
            }
        }
    }

    private var approve: some View {
        Button { answer(.approve) } label: { Label("Approve", systemImage: "checkmark") }
            .buttonStyle(DecisionButtonStyle())
            .accessibilityLabel(SampleCopy.approveLabel)
            .accessibilityHint(SampleCopy.hint)
            .accessibilityIdentifier("sample-approve")
    }

    private var deny: some View {
        Button { answer(.deny) } label: { Label("Deny", systemImage: "xmark") }
            .buttonStyle(DecisionButtonStyle())
            .accessibilityLabel(SampleCopy.denyLabel)
            .accessibilityHint(SampleCopy.hint)
            .accessibilityIdentifier("sample-deny")
    }
}
