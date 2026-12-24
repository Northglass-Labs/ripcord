import SwiftUI

/// A meaning as symbol and word in a capsule. The word is the primary label colour on a 15 % tint, so it meets AA;
/// the symbol carries the colour.
struct MeaningBadge: View {
    let meaning: Meaning

    init(_ meaning: Meaning) { self.meaning = meaning }

    var body: some View {
        HStack(spacing: 4) {
            Image(systemName: meaning.symbol).foregroundStyle(meaning.color)
            Text(meaning.word).foregroundStyle(.primary)
        }
        .font(.subheadline.weight(.semibold))
        .padding(.horizontal, 8)
        .padding(.vertical, 4)
        .background(meaning.color.opacity(0.15), in: Capsule())
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(meaning.word)
    }
}
