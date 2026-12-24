import RipcordKit
import SwiftUI

/// The time left, short, in a capsule that turns red and says `Expiring` in the last minute.
struct CountdownPill: View {
    let expiresAt: UInt64

    init(expiresAt: UInt64) { self.expiresAt = expiresAt }

    var body: some View {
        TimelineView(.periodic(from: .now, by: 1)) { context in
            let now = UInt64(max(0, context.date.timeIntervalSince1970))
            let remaining = secondsBetween(expiresAt, now)
            let urgent = Countdown.isUrgent(remaining: remaining)
            HStack(spacing: 4) {
                if urgent {
                    Image(systemName: "exclamationmark.circle.fill").foregroundStyle(.red).accessibilityHidden(true)
                    Text("Expiring")
                }
                Text(Countdown.short(remaining: remaining)).monospacedDigit()
            }
            .font(.subheadline.weight(.semibold))
            .foregroundStyle(.primary)
            .padding(.horizontal, 8)
            .padding(.vertical, 4)
            .background((urgent ? Color.red : Color.secondary).opacity(0.15), in: Capsule())
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("Time left")
            .accessibilityValue(Countdown.spoken(remaining: remaining))
        }
    }
}
