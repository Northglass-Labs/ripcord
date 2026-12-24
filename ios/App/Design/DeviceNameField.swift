import SwiftUI

/// The row with this iPhone's name, which a computer shows when it pairs. iOS tells an app only "iPhone", so the person
/// types the name.
///
/// A text field in a row reads like a fact: the pencil shows that it can be changed, and the whole row starts typing, not
/// only the letters. While typing, a button in the pencil's place clears the old name.
struct DeviceNameField: View {
    var title: String?
    @Binding var name: String
    let identifier: String
    var onSubmit: () -> Void = {}
    @FocusState private var typing: Bool

    var body: some View {
        HStack(spacing: 8) {
            VStack(alignment: .leading, spacing: 4) {
                if let title { Text(title).font(.subheadline).foregroundStyle(Palette.quiet) }
                TextField("iPhone", text: $name)
                    .font(.body)
                    .focused($typing)
                    .submitLabel(.done)
                    .onSubmit(onSubmit)
                    .accessibilityLabel("Name of this iPhone")
                    .accessibilityIdentifier(identifier)
            }
            if !typing {
                Image(systemName: "pencil").font(.footnote).foregroundStyle(Palette.quiet).accessibilityHidden(true)
            } else if !name.isEmpty {
                Button {
                    name = ""
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .foregroundStyle(Palette.quiet)
                        .contentShape(Rectangle().inset(by: -12))
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Clear the name")
            }
        }
        .settingsRow()
        .onTapGesture { typing = true }
    }
}
