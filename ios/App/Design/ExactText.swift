import SwiftUI

extension View {
    /// For text that came with a request and for commands to type: it is drawn with its own characters and no others.
    /// At the accessibility text sizes iOS hyphenates a word that is longer than its line (in text that uses its text
    /// styles), and a hyphen nobody sent reads as part of the command. It hyphenates by language, so this text is marked
    /// as being in none (`zxx`: no linguistic content).
    func exact() -> some View { typesettingLanguage(.explicit(Locale.Language(identifier: "zxx"))) }
}
