import Foundation

private func isNeutralized(_ scalar: Unicode.Scalar) -> Bool {
    switch scalar.value {
    case 0x00...0x1F, 0x7F...0x9F, 0x061C, 0x200E, 0x200F, 0x202A...0x202E, 0x2066...0x2069:
        return true
    default:
        return false
    }
}

/// Makes a name that came from the hub safe to show: control and bidirectional-formatting characters
/// (U+0000 to U+001F, U+007F to U+009F, U+061C, U+200E, U+200F, U+202A to U+202E, U+2066 to U+2069)
/// become U+FFFD, the result is trimmed and cut to 64 code points, and an empty result reads
/// `(no name)`. This is the CLI's `display_name` rule.
public func displayName(_ raw: String) -> String {
    let replaced = String(String.UnicodeScalarView(raw.unicodeScalars.map { isNeutralized($0) ? "\u{FFFD}" : $0 }))
    let trimmed = replaced.trimmingCharacters(in: .whitespacesAndNewlines)
    let cut = String(String.UnicodeScalarView(trimmed.unicodeScalars.prefix(64)))
    return cut.isEmpty ? "(no name)" : cut
}
