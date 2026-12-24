import Foundation
import RipcordCore
import Testing

@testable import RipcordKit

/// SPEC section 5.2, "Receiver display rule".
@Suite struct VisibleTextTests {
    /// Every code point of the set, as the spec lists it.
    private static let hidden: [UInt32] = {
        var all: [UInt32] = Array(0x0000...0x001F) + Array(0x007F...0x009F)
        all += [0x00AD, 0x061C, 0x180E, 0x200B, 0x200E, 0x200F, 0x2028, 0x2029]
        all += Array(0x202A...0x202E) + Array(0x2060...0x2064) + Array(0x2066...0x2069)
        all += [0xFEFF] + Array(0xFFF9...0xFFFB) + Array(0xE0000...0xE007F)
        return all
    }()

    private static func form(_ value: UInt32) -> String {
        "⟨U+" + String(repeating: "0", count: max(0, 4 - String(value, radix: 16).count)) + String(value, radix: 16).uppercased() + "⟩"
    }

    private static func scalar(_ value: UInt32) -> String { String(Unicode.Scalar(value)!) }

    @Test func the_set_has_the_size_the_spec_gives() {
        #expect(Self.hidden.count == 32 + 33 + 8 + 5 + 5 + 4 + 1 + 3 + 128)
    }

    @Test func every_character_of_the_set_is_shown_as_its_code_point_in_single_line_text() {
        for value in Self.hidden {
            #expect(VisibleText.line("a" + Self.scalar(value) + "b") == "a" + Self.form(value) + "b", "U+\(String(value, radix: 16))")
        }
    }

    @Test func every_character_of_the_set_but_newline_and_tab_is_shown_in_a_body() {
        for value in Self.hidden where value != 0x0A && value != 0x09 {
            #expect(VisibleText.body("a" + Self.scalar(value) + "b") == "a" + Self.form(value) + "b", "U+\(String(value, radix: 16))")
        }
        #expect(VisibleText.body("one\ntwo\tthree") == "one\ntwo\tthree")
    }

    @Test func single_line_text_shows_newline_and_tab() {
        #expect(VisibleText.line("a\nb\tc") == "a⟨U+000A⟩b⟨U+0009⟩c")
    }

    @Test func zero_width_joiner_and_non_joiner_stay() {
        let text = "👨\u{200D}👩\u{200D}👧 and \u{0645}\u{200C}\u{0647}"
        #expect(VisibleText.line(text) == text)
        #expect(VisibleText.body(text) == text)
    }

    @Test func ordinary_text_is_untouched() {
        let text = "Deploy café-api to production — 日本語 ✓ \u{1F600}"
        #expect(VisibleText.line(text) == text)
        #expect(VisibleText.body(text) == text)
    }

    @Test func the_characters_just_outside_the_set_stay() {
        for value: UInt32 in [0x00A0, 0x00AE, 0x061D, 0x180F, 0x200A, 0x2010, 0x2027, 0x202F, 0x205F, 0x2065, 0x206A, 0xFEFE, 0xFFF8, 0xFFFC, 0x3000, 0xE0080, 0xE0100] {
            let text = "x" + Self.scalar(value) + "y"
            #expect(VisibleText.line(text) == text, "U+\(String(value, radix: 16))")
        }
    }

    @Test func a_tag_character_beyond_four_digits_uses_five() {
        #expect(VisibleText.line("\u{E0041}") == "⟨U+E0041⟩")
    }

    @Test func a_title_of_only_hidden_characters_becomes_visible() {
        #expect(VisibleText.line("\u{200B}\u{200B}") == "⟨U+200B⟩⟨U+200B⟩")
        #expect(!VisibleText.line("\u{202E}").isEmpty)
    }

    @Test func the_output_is_a_fixed_point() {
        var everything = Self.hidden.map(Self.scalar).joined() + " plain \u{200D} \n\t"
        everything += "⟨U+200B⟩ already written"
        let line = VisibleText.line(everything)
        let body = VisibleText.body(everything)
        #expect(VisibleText.line(line) == line)
        #expect(VisibleText.body(body) == body)
        #expect(VisibleText.line("⟨U+200B⟩") == "⟨U+200B⟩")
    }

    @Test func a_card_shows_its_text_without_changing_its_bytes() throws {
        // The card as a sender wrote it, hidden characters and all.
        let json =
            "{\"v\":1,\"kind\":\"approval\",\"request_id\":\"AAECAwQFBgcICQoLDA0ODw\",\"title\":\"Pay\\u202Eevil\","
            + "\"body\":\"line\\u200Bone\\ntwo\",\"fields\":[{\"k\":\"Ho\\u0000st\",\"v\":\"a\\u2028b\"}],"
            + "\"severity\":\"warning\",\"actions\":[{\"id\":\"approve\",\"label\":\"Approve\",\"style\":\"default\"},"
            + "{\"id\":\"deny\",\"label\":\"Deny\",\"style\":\"destructive\"}],\"auth\":\"unlock\","
            + "\"created_at\":1795581172,\"expires_at\":1795581472}"
        let bytes = Data(json.utf8)
        let hashBefore = sha256(bytes)
        let card = try Card.parse(bytes)
        let shown = VisibleText(card)
        #expect(shown.title == "Pay⟨U+202E⟩evil")
        #expect(shown.body == "line⟨U+200B⟩one\ntwo")
        #expect(shown.fields.map(\.k) == ["Ho⟨U+0000⟩st"])
        #expect(shown.fields.map(\.v) == ["a⟨U+2028⟩b"])
        // What is verified, signed and stored is the original.
        #expect(card.title == "Pay\u{202E}evil")
        #expect(sha256(bytes) == hashBefore)
        #expect(Data(json.utf8) == bytes)
        #expect(try Card.parse(bytes) == card)
    }
}
