import SwiftUI
import UIKit

/// One thing worth taking along, as one big button: a tap anywhere on it copies, and so does `Copy` after pressing and
/// holding.
///
/// What lands on the clipboard is what the screen shows, with hidden characters in their visible form (`VisibleText`).
/// The raw text could carry an escape or a direction override into a terminal unseen, and leaving them out would hand over
/// something other than what was signed. Never use it for anything of a blocked request.
struct CopyButton<Face: View>: View {
    private let text: String
    private let label: String
    private let hint: String
    private let identifier: String
    private let face: Face
    @State private var copies = 0

    /// `label` is what VoiceOver reads: the thing itself with its name, so a request can be read without its buttons
    /// getting in the way.
    init(
        _ text: String, label: String, hint: String = "Copies it", identifier: String = "",
        @ViewBuilder face: () -> Face
    ) {
        self.text = text
        self.label = label
        self.hint = hint
        self.identifier = identifier
        self.face = face()
    }

    var body: some View {
        Button(action: copy) {
            face
                .multilineTextAlignment(.leading)
                .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
        }
        .buttonStyle(CopyButtonStyle())
        .contextMenu { Button("Copy", systemImage: "doc.on.doc", action: copy) }
        .accessibilityLabel(label)
        .accessibilityHint(hint)
        .accessibilityIdentifier(identifier)
        .copiedMark(text, times: copies)
    }

    private func copy() {
        UIPasteboard.general.string = text
        copies += 1
    }
}

/// The whole row answers the finger.
private struct CopyButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .background(Color.primary.opacity(configuration.isPressed ? 0.08 : 0))
            .contentShape(Rectangle())
            .animation(Motion.press, value: configuration.isPressed)
    }
}

/// The quiet sign that a tap copies.
struct CopyGlyph: View {
    var body: some View {
        Image(systemName: "doc.on.doc").font(.footnote).foregroundStyle(Palette.quiet).accessibilityHidden(true)
    }
}

extension View {
    /// Press and hold, then `name`, copies `text`: for words that are read far more often than they are taken along.
    /// VoiceOver has the same as an action.
    func copiesOnHold(_ text: String, name: String) -> some View { modifier(CopyOnHold(text: text, name: name)) }

    /// Says `Copied` in this view's corner for two seconds each time `times` goes up, with a light tap, and tells
    /// VoiceOver.
    func copiedMark(_ text: String, times: Int, alignment: Alignment = .topTrailing) -> some View {
        modifier(CopiedMark(text: text, times: times, alignment: alignment))
    }
}

private struct CopyOnHold: ViewModifier {
    let text: String
    let name: String
    @State private var copies = 0

    func body(content: Content) -> some View {
        content
            .accessibilityAction(named: Text(name), copy)
            .contextMenu { Button(name, systemImage: "doc.on.doc", action: copy) }
            .copiedMark(text, times: copies, alignment: .bottomTrailing)
    }

    private func copy() {
        UIPasteboard.general.string = text
        copies += 1
    }
}

private struct CopiedMark: ViewModifier {
    let text: String
    let times: Int
    let alignment: Alignment
    @State private var isShown = false

    /// Says so when the text holds a hidden character's visible form: pasted into a terminal it will not run.
    private var words: String { text.contains("⟨U+") ? "Copied with hidden characters shown" : "Copied" }

    func body(content: Content) -> some View {
        content
            // Outside the button, so it is a text of its own and not part of the button's label.
            .overlay(alignment: alignment) {
                if isShown {
                    Text(words)
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(Color(.systemBackground))
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 6)
                        .background(Color.primary, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                        .padding(8)
                        .accessibilityIdentifier("copied")
                        .allowsHitTesting(false)
                        .transition(.opacity)
                }
            }
            .sensoryFeedback(.impact(weight: .light), trigger: times)
            .task(id: times) {
                guard times > 0 else { return }
                withAnimation(Motion.fade) { isShown = true }
                Announce.progress(words)
                try? await Task.sleep(for: .seconds(2))
                // Copied again meanwhile: the newer copy's own two seconds count.
                guard !Task.isCancelled else { return }
                withAnimation(Motion.fade) { isShown = false }
            }
    }
}
