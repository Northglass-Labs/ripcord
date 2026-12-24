import SwiftUI
import UIKit

/// Ripcord's fixed colours. The accent (orange) comes from the asset catalog's `AccentColor`; these are the rest.
enum Palette {
    /// The house near-black the icon is drawn on.
    static let plate = Color(red: 0x0A / 255, green: 0x0A / 255, blue: 0x0A / 255)
    /// Off-white text on `plate`.
    static let onPlate = Color(red: 0xFA / 255, green: 0xFA / 255, blue: 0xFA / 255)
    /// The icon's orange, for use on `plate`.
    static let signature = Color(red: 1, green: 0x6B / 255, blue: 0x35 / 255)
    /// The grooves between the rope's strands in the mark: `#C2410C`, the brand's deep orange.
    static let ropeGroove = Color(red: 0xC2 / 255, green: 0x41 / 255, blue: 0x0C / 255)
    /// The light along each strand of the rope in the mark: `#FFA177`.
    static let ropeHighlight = Color(red: 1, green: 0xA1 / 255, blue: 0x77 / 255)
    /// Warning amber: `#B45309` in light mode, `#FBBF24` in dark mode.
    static let amber = Color(
        uiColor: UIColor { traits in
            traits.userInterfaceStyle == .dark
                ? UIColor(red: 0xFB / 255, green: 0xBF / 255, blue: 0x24 / 255, alpha: 1)
                : UIColor(red: 0xB4 / 255, green: 0x53 / 255, blue: 0x09 / 255, alpha: 1)
        })
    /// Secondary text that reaches AA on the grouped background and on cards in light and dark mode; the system's
    /// secondary grey does not.
    static let quiet = Color.primary.opacity(0.75)
    /// The red of what cannot be taken back (`Remove`, `Leave this hub`): `#991B1B` in light mode, `#FF8A80` in dark
    /// mode, both AA on a card (the system red is not on a light one). A decision never wears it (ADR-008).
    static let deny = Color(
        uiColor: UIColor { traits in
            traits.userInterfaceStyle == .dark
                ? UIColor(red: 1, green: 0x8A / 255, blue: 0x80 / 255, alpha: 1)
                : UIColor(red: 0x99 / 255, green: 0x1B / 255, blue: 0x1B / 255, alpha: 1)
        })
}
