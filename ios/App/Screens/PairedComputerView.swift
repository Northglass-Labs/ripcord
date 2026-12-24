import RipcordKit
import SwiftUI

/// One paired computer: its name, the hub it reaches this iPhone through, when it was paired, and Remove.
struct PairedComputerView: View {
    let model: SettingsViewModel
    let sender: SenderRecord
    @State private var confirmRemove = false
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        List {
            Section {
                row("Name", sender.name)
                row("Hub", model.hub(of: sender).map(SettingsViewModel.host(of:)) ?? sender.hub)
                row("Paired", String(model.pairedSince(sender).dropFirst("Paired ".count)))
            }
            Section {
                Button { confirmRemove = true } label: { Text("Remove").font(.body).foregroundStyle(Palette.deny) }
                    .accessibilityIdentifier("remove-sender")
            } footer: {
                Text("This computer will no longer be able to send requests to this iPhone.").foregroundStyle(Palette.quiet)
            }
        }
        .navigationTitle(sender.name)
        .navigationBarTitleDisplayMode(.inline)
        .alert(
            "Something went wrong", isPresented: Binding(get: { model.errorMessage != nil }, set: { if !$0 { model.errorMessage = nil } })
        ) {
            Button("OK") { model.errorMessage = nil }
        } message: {
            Text(model.errorMessage ?? "")
        }
        .confirmationDialog("Remove this sender?", isPresented: $confirmRemove, titleVisibility: .visible) {
            Button("Remove \(sender.name)", role: .destructive) {
                Task {
                    await model.remove(sender)
                    if model.errorMessage == nil { dismiss() }
                }
            }
        } message: {
            Text("\(sender.name) will no longer be able to send requests to this iPhone. Its unanswered requests are withdrawn.")
        }
    }

    private func row(_ title: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title).font(.footnote).foregroundStyle(Palette.quiet)
            Text(verbatim: value).exact()
        }
        .accessibilityElement(children: .combine)
    }
}
