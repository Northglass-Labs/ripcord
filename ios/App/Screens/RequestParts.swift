import RipcordCore
import RipcordKit
import SwiftUI

/// Badge, title and `sender · age` as one element, then the countdown pill as the next. Pressing and holding it copies
/// the title.
struct RequestHeader: View {
    @Environment(\.dynamicTypeSize) private var typeSize
    let meaning: Meaning
    let title: String
    let sender: String
    let receivedAt: UInt64
    /// Set while the request is still open; nil hides the pill.
    let expiresAt: UInt64?
    /// The combined element's identifier: `request-header`, or `sample-badge` on the sample (ADR-009).
    var identifier = "request-header"

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if typeSize.isAccessibilitySize {
                text
                pill
            } else {
                // The pill sits on the badge's row but reads after the whole header text.
                text.overlay(alignment: .topTrailing) { pill }
            }
        }
    }

    /// Badge, title and sender: one element, read in that order.
    private var text: some View {
        VStack(alignment: .leading, spacing: 12) {
            MeaningBadge(meaning)
            VStack(alignment: .leading, spacing: 4) {
                Text(verbatim: title).exact()
                    .font((typeSize.isAccessibilitySize ? Font.title3 : Font.title2).weight(.semibold))
                    .fixedSize(horizontal: false, vertical: true)
                Text(verbatim: "\(sender) · \(Age.text(receivedAt: receivedAt, now: UInt64(Date().timeIntervalSince1970)))")
                    .font(typeSize.isAccessibilitySize ? .footnote : .subheadline).foregroundStyle(Palette.quiet)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isHeader)
        .accessibilityIdentifier(identifier)
        .copiesOnHold(title, name: "Copy title")
    }

    @ViewBuilder
    private var pill: some View {
        if let expiresAt {
            CountdownPill(expiresAt: expiresAt).accessibilityIdentifier("request-countdown")
        }
    }
}

/// What the request says in its own words. A command in it is a block of its own, to read closely and to copy.
struct RequestBody: View {
    /// Words to read, or a command without the `$ ` it was written with.
    enum Piece: Equatable {
        case words(String)
        case command(String)
    }

    private let pieces: [Piece]

    /// `text` has its hidden characters already shown (`VisibleText`).
    init(_ text: String) { pieces = Self.pieces(in: text) }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            ForEach(Array(pieces.enumerated()), id: \.offset) { index, piece in
                switch piece {
                case .words(let words):
                    Paragraphs(words: words)
                case .command(let command):
                    CommandBlock(command: command, identifier: "request-command-\(commands(before: index))")
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    /// Commands are counted on their own, so the first one is number 0 whatever the request says before it.
    private func commands(before index: Int) -> Int {
        pieces[..<index].filter { piece in
            if case .command = piece { return true }
            return false
        }.count
    }

    /// A line that starts with `$ ` opens a command, which runs on to the next such line or to the end, empty lines
    /// included: a command is never cut in two, with its rest looking like an explanation.
    nonisolated static func pieces(in text: String) -> [Piece] {
        var pieces: [Piece] = []
        var lines: [String] = []
        var isCommand = false

        func close() {
            let piece = lines.joined(separator: "\n").trimmingCharacters(in: .newlines)
            if !piece.isEmpty { pieces.append(isCommand ? .command(piece) : .words(piece)) }
            lines = []
            isCommand = false
        }

        for line in text.split(separator: "\n", omittingEmptySubsequences: false) {
            if line.hasPrefix("$ "), line.count > 2 {
                close()
                isCommand = true
                lines = [String(line.dropFirst(2))]
            } else {
                lines.append(String(line))
            }
        }
        close()
        return pieces
    }
}

/// Words to read. Each line is a paragraph: the lines can come from different speakers, such as an agent's reason and
/// what its script adds, and set like one wrapped line the words of one would pass for the other's. They stay one text to
/// copy, and one for VoiceOver.
private struct Paragraphs: View {
    let words: String
    /// It grows with the text; 8 points would be lost between the largest lines.
    @ScaledMetric(relativeTo: .body) private var gap: CGFloat = 8

    var body: some View {
        VStack(alignment: .leading, spacing: gap) {
            let lines = words.split(separator: "\n", omittingEmptySubsequences: false)
            ForEach(Array(lines.enumerated()), id: \.offset) { _, line in
                Text(verbatim: String(line)).exact()
                    .font(.body)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(verbatim: words))
        .accessibilityAddTraits(.isStaticText)
        .copiesOnHold(words, name: "Copy text")
    }
}

/// A command in a request's body. Like every command in the app, a tap anywhere on it copies it.
private struct CommandBlock: View {
    let command: String
    let identifier: String
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        CopyButton(command, label: "Copy command \(command)", hint: "", identifier: identifier) {
            // The sign goes under the command at the accessibility sizes, where a line has room for few characters.
            let layout = typeSize.isAccessibilitySize
                ? AnyLayout(VStackLayout(alignment: .trailing, spacing: 4))
                : AnyLayout(HStackLayout(alignment: .firstTextBaseline, spacing: 8))
            layout {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    MachineText("$", color: Palette.quiet)
                    MachineText(command)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                CopyGlyph()
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 12)
        }
        .background(Color(.secondarySystemGroupedBackground))
        .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
    }
}

/// A value or a command as a computer means it: monospaced, so l, 1 and I differ, and with no character added.
private struct MachineText: View {
    private let text: String
    private let color: Color
    @Environment(\.dynamicTypeSize) private var typeSize

    init(_ text: String, color: Color = .primary) {
        self.text = text
        self.color = color
    }

    var body: some View {
        Text(verbatim: text).exact()
            .font((typeSize.isAccessibilitySize ? Font.footnote : Font.callout).monospaced())
            .foregroundStyle(color)
            .fixedSize(horizontal: false, vertical: true)
    }
}

/// The card's fields, each a row that copies its value on a tap: the key small and quiet, the value under it. Long values
/// wrap, and an unbroken one breaks anywhere.
struct FieldsCard: View {
    private let rows: [(key: String, value: String)]
    /// Each row's identifier is this and its number.
    private let prefix: String

    init(fields: [CardField]) {
        self.init(rows: fields.map { (key: $0.k, value: $0.v) }, prefix: "request-field")
    }

    init(rows: [(key: String, value: String)], prefix: String = "sample-field") {
        self.rows = rows.map { (key: VisibleText.line($0.key), value: VisibleText.line($0.value)) }
        self.prefix = prefix
    }

    var body: some View {
        VStack(spacing: 0) {
            ForEach(Array(rows.enumerated()), id: \.offset) { index, row in
                if index > 0 { RowDivider() }
                CopyButton(row.value, label: "\(row.key): \(row.value)", identifier: "\(prefix)-\(index)") {
                    VStack(alignment: .leading, spacing: 2) {
                        HStack(alignment: .firstTextBaseline, spacing: 8) {
                            Text(verbatim: row.key).exact().font(.caption).foregroundStyle(Palette.quiet)
                            Spacer(minLength: 0)
                            CopyGlyph()
                        }
                        MachineText(row.value)
                    }
                    .padding(.horizontal, 16)
                    .padding(.vertical, 10)
                }
            }
        }
        .background(Color(.secondarySystemGroupedBackground))
        .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
    }
}

/// Says who signed the card. Shown only for a verified card.
struct VerificationLine: View {
    let sender: String

    var body: some View {
        // One Text with an inline symbol, so it is a single plain text element like the body.
        (Text(Image(systemName: "checkmark.seal.fill")).foregroundColor(.green)
            + Text(" Signed by \(sender) · end-to-end encrypted").foregroundColor(Color.primary.opacity(0.75)))
            .font(.footnote)
            .frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityLabel("Signed by \(sender), end-to-end encrypted")
            .accessibilityIdentifier("request-verified")
    }
}

/// A collapsed `Details` group of label and value rows. The rows named in `copying` copy their value on a tap.
struct RequestDetails: View {
    let rows: [(label: String, value: String)]
    var copying: Set<String> = []
    @State private var expanded = false

    var body: some View {
        DisclosureGroup("Details", isExpanded: $expanded) {
            VStack(alignment: .leading, spacing: 8) {
                ForEach(Array(rows.enumerated()), id: \.offset) { _, row in
                    if copying.contains(row.label) {
                        CopyButton(row.value, label: "\(row.label): \(row.value)") {
                            HStack(alignment: .firstTextBaseline, spacing: 8) {
                                words(row.label, row.value)
                                CopyGlyph()
                            }
                        }
                    } else {
                        words(row.label, row.value).accessibilityElement(children: .combine)
                    }
                }
            }
            .padding(.top, 8)
        }
        .font(.subheadline)
        .accessibilityIdentifier("request-details")
    }

    private func words(_ label: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(verbatim: label).font(.caption).foregroundStyle(Palette.quiet)
            Text(verbatim: value).exact().font(.footnote).foregroundStyle(.primary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// What came of the sample request, with its symbol and its words. A real request has the receipt (`AnswerReceipt`)
/// instead, which says what the hub holds. VoiceOver hears it when it takes the buttons' place.
struct OutcomeLine: View {
    let meaning: Meaning
    let text: String
    var identifier = "request-state"
    /// True caps the text at two lines at accessibility sizes, which suits a short outcome; the sample's is a sentence.
    var capsLines = true
    @State private var bounce = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: meaning.symbol)
                .foregroundStyle(meaning.color)
                .symbolEffect(.bounce, options: .nonRepeating, value: reduceMotion ? false : bounce)
            Text(text).font(.headline).foregroundStyle(.primary).lineLimit(capsLines && typeSize.isAccessibilitySize ? 2 : nil)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }
        .padding(12)
        .background(meaning.color.opacity(0.15), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(text)
        .accessibilityIdentifier(identifier)
        .onAppear {
            bounce = true
            Announce.result(text)
        }
    }
}

/// A request Ripcord refused to show: why, and nothing from the card, so nothing to copy either.
struct BlockedRequestView: View {
    let reason: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Image(systemName: "hand.raised.fill").font(.largeTitle).foregroundStyle(.red).accessibilityHidden(true)
            Text(RowPresentation.blockedTitle).font(.title2.weight(.semibold))
            Text("It did not come from a computer you paired, or it changed on the way. Nothing in it was shown or signed.")
                .font(.body)
            if let reason {
                RequestDetails(rows: [("Reason", reason)])
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("request-blocked")
    }
}

/// A request that is not blocked but whose stored card this version of Ripcord cannot read: it says so, keeps the
/// request's identity under Details, and offers nothing to answer.
struct UnreadableRequestView: View {
    let rows: [(label: String, value: String)]

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Image(systemName: "questionmark.circle").font(.largeTitle).foregroundStyle(Palette.quiet).accessibilityHidden(true)
            Text("Ripcord cannot show this request").font(.title2.weight(.semibold))
            Text("Its stored copy cannot be read, so it cannot be shown or answered here. Ask the sender to send a new request.")
                .font(.body)
            RequestDetails(rows: rows, copying: Set(rows.map(\.label)))
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("request-unreadable")
    }
}
