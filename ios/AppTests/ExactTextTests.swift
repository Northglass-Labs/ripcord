import SwiftUI
import Testing

@testable import Ripcord

/// At the accessibility text sizes iOS hyphenates a word that is longer than its line, when the text uses one of its text
/// styles, as all of this app's does. In a command or a request that is a character nobody sent.
@MainActor @Suite struct ExactTextTests {
    /// `text` at the largest text size, in lines that have room for ten monospaced characters.
    private func drawn(_ text: some View) -> Data? {
        let largest = UITraitCollection(preferredContentSizeCategory: .accessibilityExtraExtraExtraLarge)
        let size = UIFont.preferredFont(forTextStyle: .body, compatibleWith: largest).pointSize
        let character = ("0" as NSString).size(withAttributes: [.font: UIFont.monospacedSystemFont(ofSize: size, weight: .regular)]).width
        return ImageRenderer(
            content: text.font(.body.monospaced()).fixedSize(horizontal: false, vertical: true)
                .frame(width: character * 10.8, height: size * 4, alignment: .topLeading).background(Color.white)
                .environment(\.dynamicTypeSize, .accessibility5)
        ).uiImage?.pngData()
    }

    @Test func a_word_longer_than_its_line_is_broken_without_a_hyphen() throws {
        let word = "internationalization"
        let broken = try #require(drawn(Text(verbatim: "internatio\nnalization")))
        #expect(drawn(Text(verbatim: word).exact()) == broken)
        #expect(drawn(Text(verbatim: word)) != broken, "iOS adds none any more: `exact` is no longer needed")
    }
}
