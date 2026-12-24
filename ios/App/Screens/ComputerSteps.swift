import SwiftUI

/// What to do on the computer, both steps always in view: a person may well have the app before the tool.
struct ComputerSteps: View {
    /// On a Mac and on Linux. The README and the page below name the same command.
    static let installCommand = "brew install northglass-labs/tap/ripcord"
    static let installPage = URL(string: "https://getripcord.app/install")!

    var body: some View {
        VStack(alignment: .leading, spacing: 24) {
            step(1, "Install the tool on your computer") {
                CommandChip(Self.installCommand)
                HStack(spacing: 8) {
                    note("No Homebrew? Open getripcord.app/install on the computer.")
                    ShareLink(item: Self.installPage) {
                        Image(systemName: "square.and.arrow.up")
                            .font(.body.weight(.semibold))
                            .frame(minWidth: 44, minHeight: 44)
                            .contentShape(Rectangle())
                    }
                    .foregroundStyle(Color.accentColor)
                    .accessibilityLabel("Send the install page to your computer")
                    .accessibilityIdentifier("install-share")
                }
                .padding(.trailing, 4)
            }
            step(2, "Pair it with this iPhone") {
                CommandChip("ripcord setup")
                note("Then scan the code it shows.")
            }
        }
    }

    private func step(_ number: Int, _ title: String, @ViewBuilder content: () -> some View) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Image(systemName: "\(number).circle.fill").foregroundStyle(Color.accentColor).accessibilityHidden(true)
                Text(title).fixedSize(horizontal: false, vertical: true)
            }
            .font(.headline)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("Step \(number): \(title)")
            .accessibilityAddTraits(.isHeader)
            content()
        }
    }

    private func note(_ text: String) -> some View {
        Text(text)
            .font(.footnote)
            .foregroundStyle(Palette.quiet)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.leading, 16)
    }
}
