import Foundation
import SwiftUI
import Testing

@testable import Ripcord

/// How a request's text is cut into words to read and commands to read closely and copy.
@Suite struct RequestBodyTests {
    private typealias Piece = RequestBody.Piece

    @Test func a_command_is_shown_without_its_prompt() {
        let body = "Why: the release needs it\nPushes to a shared branch\n$ git push origin main"
        #expect(
            RequestBody.pieces(in: body)
                == [.words("Why: the release needs it\nPushes to a shared branch"), .command("git push origin main")])
    }

    /// Cut at a line break or an empty line, the rest would read as an explanation of the first part, and a copy would
    /// hold only that part.
    @Test func a_command_of_several_lines_is_never_cut_in_two() {
        let body = "Why: it shows a file\n$ cat <<'END' | sh\nThis only lists files\n\nEND\n\necho done\n"
        #expect(
            RequestBody.pieces(in: body)
                == [
                    .words("Why: it shows a file"),
                    .command("cat <<'END' | sh\nThis only lists files\n\nEND\n\necho done"),
                ])
    }

    @Test func two_commands_are_two_things_to_copy() {
        #expect(RequestBody.pieces(in: "$ make\n$ make install") == [.command("make"), .command("make install")])
    }

    @Test func a_dollar_sign_alone_makes_no_command() {
        for body in ["$5 is due today", "$ ", "Costs $ 5", " $ ls"] {
            #expect(RequestBody.pieces(in: body) == [Piece.words(body)], "\(body)")
        }
    }

    /// The lines of a request can come from different speakers, such as an agent's reason and what its script adds. Set
    /// like one wrapped line, the words of one would pass for the other's.
    @Test(arguments: [(DynamicTypeSize.large, 8.0), (.accessibility5, 20)]) @MainActor
    func every_line_is_a_paragraph_of_its_own(size: DynamicTypeSize, gap: Double) {
        func height(_ text: String) -> Double {
            UIHostingController(rootView: RequestBody(text).environment(\.dynamicTypeSize, size))
                .sizeThatFits(in: CGSize(width: 340, height: CGFloat.infinity)).height
        }
        let line = height("One")
        #expect(height("One\nTwo") >= 2 * line + gap - 0.5, "the gap grows with the text")
        #expect(height("One\n\nTwo") > height("One\nTwo"), "an empty line stays visible")
    }

    /// What is signed is what is shown: each piece is one unbroken part of the text, and between two of them stand only a
    /// prompt and line breaks.
    @Test func nothing_is_left_out() throws {
        var rest = Substring("One\n\n\nTwo\n$ three\n  four\n\n\n$ five\nsix\n\n  seven  \n")
        for piece in RequestBody.pieces(in: String(rest)) {
            let text = switch piece {
            case .words(let words): words
            case .command(let command): command
            }
            let found = try #require(rest.range(of: text), "\(text)")
            let between = String(rest[..<found.lowerBound])
            #expect(between.trimmingCharacters(in: CharacterSet(charactersIn: "$ \n")).isEmpty, "before \(text)")
            rest = rest[found.upperBound...]
        }
        #expect(rest == "\n")
    }
}
