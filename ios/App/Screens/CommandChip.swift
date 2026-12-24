import SwiftUI
import UIKit

/// A command to run on the computer, in the monospaced design. A tap anywhere on it copies it.
struct CommandChip: View {
    let command: String
    @Environment(\.dynamicTypeSize) private var typeSize
    @State private var copied = false
    @State private var reset: Task<Void, Never>?

    init(_ command: String) { self.command = command }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Button(action: copy) {
                // Under the command at the accessibility sizes, where a line has room for few characters.
                let layout = typeSize.isAccessibilitySize
                    ? AnyLayout(VStackLayout(alignment: .trailing, spacing: 0)) : AnyLayout(HStackLayout(spacing: 8))
                layout {
                    Text(verbatim: command)
                        .exact()
                        .font(.body.monospaced())
                        .foregroundStyle(.primary)
                        .multilineTextAlignment(.leading)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    Image(systemName: copied ? "checkmark" : "doc.on.doc")
                        .font(.body.weight(.semibold))
                        .foregroundStyle(Color.accentColor)
                        .frame(minWidth: 44, minHeight: 44)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Copy command \(command)")
            if copied {
                Label("Copied", systemImage: "checkmark.circle.fill")
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(.primary)
                    .transition(.opacity)
            }
        }
        .padding(.leading, 16)
        .padding(.trailing, typeSize.isAccessibilitySize ? 16 : 4)
        .padding(.vertical, typeSize.isAccessibilitySize ? 12 : 4)
        .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .animation(.easeInOut(duration: 0.15), value: copied)
    }

    private func copy() {
        UIPasteboard.general.string = command
        copied = true
        UIAccessibility.post(notification: .announcement, argument: "Copied")
        reset?.cancel()
        reset = Task {
            try? await Task.sleep(for: .seconds(2))
            if !Task.isCancelled { copied = false }
        }
    }
}
