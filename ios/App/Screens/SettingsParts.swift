import SwiftUI

/// A grouped block of Settings rows: an optional header above, a rounded card of rows with hairline dividers, and an
/// optional footer below. Settings draws these in a `ScrollView` rather than a `List`, because the accessibility
/// audit reports false "Dynamic Type partially unsupported" findings on whichever list rows the larger text pushes
/// off screen.
struct SettingsGroup<Content: View>: View {
    var header: String?
    var footer: String?
    @ViewBuilder var content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let header {
                Text(header)
                    .font(.footnote)
                    .textCase(.uppercase)
                    .foregroundStyle(Palette.quiet)
                    .padding(.horizontal, 16)
                    .accessibilityAddTraits(.isHeader)
            }
            VStack(alignment: .leading, spacing: 0) {
                content
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            if let footer {
                Text(footer)
                    .font(.footnote)
                    .foregroundStyle(Palette.quiet)
                    .padding(.horizontal, 16)
            }
        }
    }
}

extension View {
    /// One row of a `SettingsGroup`: padded, at least 44 points tall, leading aligned.
    func settingsRow() -> some View {
        padding(.horizontal, 16)
            .padding(.vertical, 12)
            .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
            .contentShape(Rectangle())
    }
}

extension View {
    /// Makes the whole width of a button's label answer a tap, not only its text.
    func fullWidthTap() -> some View {
        frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
    }
}

/// The hairline between two rows of a `SettingsGroup`.
struct RowDivider: View {
    var body: some View { Divider().padding(.leading, 16) }
}

/// The trailing chevron of a row that opens another screen.
struct RowChevron: View {
    var body: some View {
        Image(systemName: "chevron.right")
            .font(.footnote.weight(.semibold))
            .foregroundStyle(Palette.quiet)
            .accessibilityHidden(true)
    }
}
