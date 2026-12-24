import SwiftUI

/// What Ripcord does to keep an answer yours, in five points. It claims no more than the app can show.
struct SecurityExplainerView: View {
    static let points: [(symbol: String, title: String, detail: String)] = [
        ("signature", "Your answer is signed on this iPhone",
         "The key that signs it never leaves this phone."),
        ("lock.fill", "Requests are end-to-end encrypted",
         "From the computer to this iPhone."),
        ("server.rack", "The hub and the push relay carry only ciphertext",
         "They cannot answer for you."),
        ("hand.raised.fill", "Anything that does not verify is blocked",
         "Ripcord never shows it."),
        ("clock.badge.xmark", "A missing answer is never a yes",
         "No answer means no approval."),
    ]

    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        let layout = typeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 8)) : AnyLayout(HStackLayout(alignment: .top, spacing: 12))
        List {
            ForEach(Self.points, id: \.title) { point in
                layout {
                    Image(systemName: point.symbol)
                        .foregroundStyle(.tint)
                        .frame(width: typeSize.isAccessibilitySize ? nil : 28, alignment: .leading)
                        .accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 4) {
                        Text(point.title).font(.headline)
                        Text(point.detail).font(.subheadline).foregroundStyle(Palette.quiet)
                    }
                }
                .padding(.vertical, 4)
                .accessibilityElement(children: .combine)
            }
        }
        .accessibilityIdentifier("security-explainer")
        .navigationTitle("How Ripcord protects you")
        .navigationBarTitleDisplayMode(.inline)
    }
}
