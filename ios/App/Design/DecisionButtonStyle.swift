import SwiftUI

/// The one look both answers share (ADR-008): the label colour as the fill, the background colour on it, 21:1 in light
/// and in dark. Approve and Deny differ in a word, a symbol and a fixed place, never in colour, size, weight or motion,
/// so neither is the easier one to press. While its answer is on its way the button is an outline: still the thing that
/// was pressed, and plainly not a result.
struct DecisionButtonStyle: ButtonStyle {
    var isSending = false

    func makeBody(configuration: Configuration) -> some View {
        Face(configuration: configuration, isSending: isSending)
    }

    private struct Face: View {
        let configuration: ButtonStyleConfiguration
        let isSending: Bool
        @Environment(\.isEnabled) private var isEnabled
        @Environment(\.accessibilityReduceMotion) private var reduceMotion

        private var isFilled: Bool { isEnabled && !isSending }

        private var ink: Color {
            if isFilled { return Color(.systemBackground) }
            return isSending ? .primary : Palette.quiet
        }

        var body: some View {
            let shape = RoundedRectangle(cornerRadius: 16, style: .continuous)
            configuration.label
                .font(.headline)
                .multilineTextAlignment(.center)
                .foregroundStyle(ink)
                .padding(.horizontal, 16)
                .padding(.vertical, 12)
                .frame(maxWidth: .infinity, minHeight: 56)
                .background(isFilled ? Color.primary : Color.primary.opacity(0.06), in: shape)
                .overlay { shape.strokeBorder(Color.primary.opacity(isFilled ? 0 : 0.3), lineWidth: 1) }
                .contentShape(shape)
                // With Reduce Motion the press dims instead of shrinking.
                .scaleEffect(configuration.isPressed && !reduceMotion ? 0.96 : 1)
                .opacity(configuration.isPressed && reduceMotion ? 0.7 : 1)
                .animation(configuration.isPressed ? Motion.press : Motion.release, value: configuration.isPressed)
        }
    }
}
