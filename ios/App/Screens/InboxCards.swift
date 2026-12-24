import RipcordKit
import RipcordSample
import SwiftUI

private func date(_ seconds: UInt64) -> Date { Date(timeIntervalSince1970: TimeInterval(seconds)) }

/// A request waiting for an answer: severity, title, sender and age, and the time left.
struct WaitingCard: View {
    let item: InboxItem
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        let row = RowPresentation(item)
        let now = UInt64(max(0, Date().timeIntervalSince1970))
        let age = Age.text(receivedAt: item.record.receivedAt, now: now)
        let badge = row.severity.map { MeaningBadge($0) }
        let sending = item.record.state == .answering
        let layout = typeSize.isAccessibilitySize ? AnyLayout(VStackLayout(alignment: .leading, spacing: 8)) : AnyLayout(HStackLayout(spacing: 8))
        VStack(alignment: .leading, spacing: 8) {
            layout {
                if let badge { badge }
                if !typeSize.isAccessibilitySize { Spacer(minLength: 0) }
                if sending {
                    MeaningBadge(.sending)
                } else {
                    CountdownPill(expiresAt: item.record.expiresAt)
                }
            }
            Text(verbatim: row.title).exact().font(.headline).lineLimit(3)
            Text(verbatim: "\(row.sender ?? "Unknown sender") · \(age)")
                .font(.subheadline).foregroundStyle(Palette.quiet)
        }
        .padding(.vertical, 4)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(
            [(sending ? "Sending answer" : row.severity?.word), row.title, row.sender, age]
                .compactMap { $0 }.joined(separator: ", "))
        // Read when the row is focused, as of the last refresh; it does not tick, so VoiceOver stays quiet.
        .accessibilityValue(sending ? "" : Self.timeLeft(item.record.expiresAt, now: now))
    }
}

extension WaitingCard {
    /// What VoiceOver says for the time left: `Expiring, 40 seconds` in the last minute, else `4 minutes, 32 seconds`.
    static func timeLeft(_ expiresAt: UInt64, now: UInt64) -> String {
        let remaining = secondsBetween(expiresAt, now)
        if Countdown.isUrgent(remaining: remaining) { return "Expiring, \(remaining) seconds" }
        return Countdown.spoken(remaining: remaining)
    }
}

/// A request that is no longer waiting: outcome, title, sender and the time it arrived.
struct HistoryRow: View {
    let item: InboxItem
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        let row = RowPresentation(item)
        let meaning = Meaning.outcome(item.record.state)
        let time = date(item.record.receivedAt).formatted(date: .omitted, time: .shortened)
        // A blocked row says why in plain words; its stored reason code is under the request's Details.
        let detail = item.record.state == .blocked ? BlockedReason.words(item.record.blockedReason) : row.sender
        let layout = typeSize.isAccessibilitySize ? AnyLayout(VStackLayout(alignment: .leading, spacing: 4)) : AnyLayout(HStackLayout(spacing: 8))
        VStack(alignment: .leading, spacing: 4) {
            layout {
                if let meaning { MeaningBadge(meaning) }
                if !typeSize.isAccessibilitySize { Spacer(minLength: 0) }
                Text(time).font(.subheadline).monospacedDigit().foregroundStyle(Palette.quiet)
            }
            Text(verbatim: row.title).exact().font(.body).lineLimit(2)
            if let detail { Text(verbatim: detail).font(.subheadline).foregroundStyle(Palette.quiet) }
        }
        .padding(.vertical, 2)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(
            [meaning?.word, row.title, detail, time].compactMap { $0 }.joined(separator: ", "))
    }
}

/// A line at the top of the inbox: something is wrong, with the fix when there is one. The fix is a setup action, so
/// it takes the brand-orange button, whose label reaches AA in light and dark.
struct InboxBanner: View {
    let text: String
    var action: (title: String, run: () -> Void)?

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Label {
                Text(text).font(.subheadline).foregroundStyle(.primary).fixedSize(horizontal: false, vertical: true)
            } icon: {
                Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(Palette.amber)
            }
            if let action {
                Button(action.title, action: action.run).buttonStyle(.ripcordProminentCompact)
            }
        }
        .padding(.vertical, 4)
        .accessibilityElement(children: action == nil ? .combine : .contain)
    }
}

extension View {
    /// A warning card: the amber 15 % tint over the card colour, as badges are tinted, with the cards' corners.
    func warningCard() -> some View {
        let shape = RoundedRectangle(cornerRadius: 16, style: .continuous)
        return padding(16)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Palette.amber.opacity(0.15), in: shape)
            .background(Color(uiColor: .secondarySystemGroupedBackground), in: shape)
    }
}

/// The inbox with no requests: the plate with the mark, one sentence, and where to go next. An iPhone with no paired
/// computer is shown how to pair; a paired one is told that new requests appear here (the toolbar's + still pairs
/// another computer).
struct EmptyInbox: View {
    let isPaired: Bool
    let canPair: Bool
    let onPair: () -> Void
    let onSample: () -> Void

    var body: some View {
        VStack(spacing: 16) {
            MarkPlate(size: 88).accessibilityHidden(true)
            Text(isPaired ? "No requests right now" : "No requests yet")
                .font(.title3.weight(.semibold))
                .multilineTextAlignment(.center)
                .accessibilityIdentifier("inbox-empty-title")
            Text(
                isPaired
                    ? "New requests appear here when they arrive."
                    : "Pair this iPhone with the computer your agents or scripts run on. What they ask then arrives here."
            )
                .font(.body)
                .foregroundStyle(.primary)
                .multilineTextAlignment(.center)
                .accessibilityIdentifier("inbox-empty-body")
            if !isPaired {
                Button("Pair a computer", action: onPair)
                    .buttonStyle(.ripcordProminentCompact)
                    .disabled(!canPair)
                    .accessibilityIdentifier("pair-button")
            }
            Button(SampleCopy.entry, action: onSample)
                .buttonStyle(.bordered)
                .tint(.primary)
                .accessibilityIdentifier("sample-request-button")
            NavigationLink("How Ripcord protects you") { SecurityExplainerView() }
                .accessibilityIdentifier("security-explainer-link")
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 24)
        .listRowBackground(Color.clear)
    }
}
