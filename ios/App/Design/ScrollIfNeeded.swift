import SwiftUI

/// Content that is as tall as it needs, and scrolls where there is less room than that. It is one view at every text
/// size: `ViewThatFits` would swap a plain copy for a scrolling one, and the accessibility audit reports the copy that goes
/// as text that does not grow.
struct ScrollIfNeeded<Content: View>: View {
    @ViewBuilder let content: Content

    var body: some View {
        UpToIdealHeight {
            ScrollView { content }.scrollBounceBehavior(.basedOnSize)
        }
    }
}

/// Its one child's ideal height, or the height on offer where that is less.
private struct UpToIdealHeight: Layout {
    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        guard let child = subviews.first else { return .zero }
        let ideal = child.sizeThatFits(ProposedViewSize(width: proposal.width, height: nil))
        return CGSize(width: proposal.width ?? ideal.width, height: min(ideal.height, proposal.height ?? ideal.height))
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        subviews.first?.place(at: bounds.origin, proposal: ProposedViewSize(bounds.size))
    }
}
