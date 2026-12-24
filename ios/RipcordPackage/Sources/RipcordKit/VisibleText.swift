import Foundation
import RipcordCore

/// What a card's text looks like on screen (SPEC section 5.2, "Receiver display rule"). Card text arrives exactly as
/// the sender wrote it, so a title can hide a right-to-left override or a zero-width space. This shows each hidden
/// character as `⟨U+XXXX⟩` (capital hex, at least four digits) instead.
///
/// It changes only what is displayed. A card's hash and signature are over the bytes as sent, and the archive keeps
/// those bytes: never run this on text that is verified, signed or stored.
public struct VisibleText: Equatable, Sendable {
    /// The card's title, on one line.
    public let title: String
    /// The card's body, if it has one; newline and tab stay.
    public let body: String?
    /// The card's fields, keys and values on one line each.
    public let fields: [CardField]

    /// The display text of `card`.
    public init(_ card: Card) {
        title = Self.line(card.title)
        body = card.body.map(Self.body)
        fields = card.fields.map { CardField(k: Self.line($0.k), v: Self.line($0.v)) }
    }

    /// Single-line text (a title, a field key or a field value): every character of the set is shown, newline and
    /// tab included. Idempotent.
    public static func line(_ text: String) -> String { render(text, keepingLineBreaks: false) }

    /// Multi-line text (a body): newline and tab stay, every other character of the set is shown. Idempotent.
    public static func body(_ text: String) -> String { render(text, keepingLineBreaks: true) }

    private static func render(_ text: String, keepingLineBreaks: Bool) -> String {
        // Most text has nothing to show; skip building a second string.
        guard text.unicodeScalars.contains(where: isHidden) else { return text }
        var out = String.UnicodeScalarView()
        for scalar in text.unicodeScalars {
            if isHidden(scalar), !(keepingLineBreaks && (scalar == "\n" || scalar == "\t")) {
                out.append(contentsOf: form(scalar).unicodeScalars)
            } else {
                out.append(scalar)
            }
        }
        return String(out)
    }

    /// `⟨U+XXXX⟩`, with at least four hex digits.
    private static func form(_ scalar: Unicode.Scalar) -> String {
        let hex = String(scalar.value, radix: 16, uppercase: true)
        return "⟨U+" + String(repeating: "0", count: max(0, 4 - hex.count)) + hex + "⟩"
    }

    /// The set: U+0000 to U+001F, U+007F to U+009F, U+00AD, U+061C, U+180E, U+200B, U+200E, U+200F, U+2028, U+2029,
    /// U+202A to U+202E, U+2060 to U+2064, U+2066 to U+2069, U+FEFF, U+FFF9 to U+FFFB and U+E0000 to U+E007F.
    /// U+200C and U+200D are not in it.
    static func isHidden(_ scalar: Unicode.Scalar) -> Bool {
        switch scalar.value {
        case 0x0000...0x001F, 0x007F...0x009F, 0x00AD, 0x061C, 0x180E, 0x200B, 0x200E, 0x200F, 0x2028, 0x2029,
            0x202A...0x202E, 0x2060...0x2064, 0x2066...0x2069, 0xFEFF, 0xFFF9...0xFFFB, 0xE0000...0xE007F:
            return true
        default:
            return false
        }
    }
}
