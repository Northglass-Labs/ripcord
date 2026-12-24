import SwiftUI

/// Light or dark, as chosen in Settings; `system` follows the iPhone.
enum Appearance: String, CaseIterable {
    case system, light, dark

    /// Where the choice is kept. A launch argument with this name (`-RipcordAppearance dark`) wins over the kept choice,
    /// as for every default; the UI tests use that.
    static let key = "RipcordAppearance"

    var word: String {
        switch self {
        case .system: "System"
        case .light: "Light"
        case .dark: "Dark"
        }
    }

    var symbol: String {
        switch self {
        case .system: "circle.lefthalf.filled"
        case .light: "sun.max"
        case .dark: "moon"
        }
    }

    fileprivate var style: UIUserInterfaceStyle {
        switch self {
        case .system: .unspecified
        case .light: .light
        case .dark: .dark
        }
    }
}

extension View {
    /// Shows the app's window, and so whatever is presented in it, in `appearance`.
    func appearance(_ appearance: Appearance) -> some View {
        background(SceneAppearance(style: appearance.style).accessibilityHidden(true))
    }
}

/// Puts the style on the window's scene. `preferredColorScheme` would have to be set again on every sheet, and does not
/// go back to the iPhone's own setting while one is open. An override on the window reaches every sheet too, but leaves
/// Apple's accessibility audit resolving the title of a sheet in the other appearance.
private struct SceneAppearance: UIViewRepresentable {
    let style: UIUserInterfaceStyle

    func makeUIView(context: Context) -> Carrier { Carrier() }
    func updateUIView(_ carrier: Carrier, context: Context) { carrier.style = style }

    final class Carrier: UIView {
        var style = UIUserInterfaceStyle.unspecified { didSet { apply() } }

        /// Before the first frame is drawn, so the app never flashes in the other appearance.
        override func didMoveToWindow() {
            super.didMoveToWindow()
            apply()
        }

        private func apply() {
            guard let scene = window?.windowScene else { return }
            if style != .unspecified {
                scene.traitOverrides.userInterfaceStyle = style
            } else if scene.traitOverrides.contains(UITraitUserInterfaceStyle.self) {
                scene.traitOverrides.remove(UITraitUserInterfaceStyle.self)
            }
        }
    }
}
