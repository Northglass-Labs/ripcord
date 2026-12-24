import SwiftUI

/// The brand-orange primary button for setup and pairing actions (never for a decision). The label is white on the
/// light-mode orange and the plate's near-black on the dark-mode orange, so it meets AA in both; a disabled button
/// drops the fill and dims the label, because an explicit label colour would otherwise hide the system's dimming.
struct ProminentButtonStyle: ButtonStyle {
    var fullWidth = true

    func makeBody(configuration: Configuration) -> some View {
        StyledLabel(configuration: configuration, fullWidth: fullWidth)
    }

    private struct StyledLabel: View {
        let configuration: ButtonStyleConfiguration
        let fullWidth: Bool
        @Environment(\.isEnabled) private var isEnabled
        @Environment(\.colorScheme) private var scheme

        var body: some View {
            configuration.label
                .font(.headline)
                .foregroundStyle(isEnabled ? (scheme == .dark ? Palette.plate : Color.white) : Color.secondary)
                .multilineTextAlignment(.center)
                .frame(maxWidth: fullWidth ? .infinity : nil, minHeight: 28)
                .padding(.horizontal, 20)
                .padding(.vertical, 12)
                .background(
                    isEnabled ? AnyShapeStyle(Color.accentColor) : AnyShapeStyle(Color.primary.opacity(0.12)),
                    in: RoundedRectangle(cornerRadius: 14, style: .continuous)
                )
                .opacity(configuration.isPressed ? 0.8 : 1)
                .contentShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
        }
    }
}

extension ButtonStyle where Self == ProminentButtonStyle {
    /// The brand-orange primary button, full width.
    static var ripcordProminent: ProminentButtonStyle { ProminentButtonStyle() }
    /// The brand-orange primary button sized to its label.
    static var ripcordProminentCompact: ProminentButtonStyle { ProminentButtonStyle(fullWidth: false) }
}
