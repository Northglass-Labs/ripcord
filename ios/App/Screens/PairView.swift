import SwiftUI
import UIKit

/// The pairing sheet: start, connecting, compare the code, then paired or failed.
struct PairView: View {
    let app: AppModel
    @State private var model: PairViewModel
    @State private var showScanner: Bool
    @Environment(\.dismiss) private var dismiss
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @ScaledMetric(relativeTo: .largeTitle) private var codeSize: CGFloat = 52

    /// `scansAtOnce` opens the scanner with the sheet, for a button that already said Scan. Closing the scanner leaves the
    /// sheet, where the link can be pasted.
    init(app: AppModel, scansAtOnce: Bool = false) {
        self.app = app
        _model = State(initialValue: app.makePairViewModel())
        _showScanner = State(initialValue: scansAtOnce)
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 24) {
                    switch model.phase {
                    case .entering: start
                    case .claiming: connecting
                    case .showingCode(let code): showing(code)
                    case .paired(let name): paired(name)
                    case .failed(let message): failed(message)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(16)
                .transition(.opacity)
            }
            .background(Color(.systemGroupedBackground))
            .animation(reduceMotion ? nil : .easeInOut(duration: 0.2), value: model.phase)
            .navigationTitle("Pair a computer")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    if case .paired = model.phase {
                        EmptyView()
                    } else {
                        Button { Task { await model.cancel(); dismiss() } } label: { Image(systemName: "xmark") }
                            .accessibilityLabel("Cancel")
                            .accessibilityIdentifier("pair-cancel")
                    }
                }
            }
            .sensoryFeedback(.success, trigger: model.phase) { _, new in
                if case .paired = new { return true }
                return false
            }
        }
        // Swiping the sheet away is a cancel too: a new inbox must be taken back and the pairing declined.
        .onDisappear { Task { await model.cancel() } }
        .interactiveDismissDisabled(model.isBusy)
        .fullScreenCover(isPresented: $showScanner) {
            ScannerScreen(
                onCode: { code in
                    showScanner = false
                    model.submit(text: code)
                },
                onPaste: { showScanner = false }
            )
        }
    }

    // MARK: Start

    private var start: some View {
        VStack(alignment: .leading, spacing: 24) {
            ComputerSteps()
            if !app.canPair {
                Label(app.problem ?? "Pairing is not available", systemImage: "exclamationmark.triangle.fill")
                    .font(.body)
            }
            VStack(spacing: 12) {
                Button {
                    showScanner = true
                } label: {
                    Label("Scan the code", systemImage: "qrcode.viewfinder")
                }
                .buttonStyle(.ripcordProminent)
                .disabled(!app.canPair)
                .accessibilityIdentifier("pair-scan-button")

                PasteButton(payloadType: String.self) { strings in
                    let text = strings.first ?? ""
                    Task { @MainActor in model.submit(text: text) }
                }
                .buttonBorderShape(.roundedRectangle)
                .tint(.primary)
                .controlSize(.large)
                .frame(maxWidth: .infinity)
                .disabled(!app.canPair)
                .accessibilityLabel("Paste the link")
                .accessibilityIdentifier("pair-paste-button")

                Text("Connected to the computer from this iPhone? Copy the link that it shows and paste it here.")
                    .font(.footnote)
                    .foregroundStyle(Palette.quiet)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 16)
            }
            nameRow
        }
    }

    private var nameRow: some View {
        VStack(alignment: .leading, spacing: 8) {
            DeviceNameField(
                title: "Name of this iPhone", name: Binding(get: { model.deviceName }, set: { model.deviceName = $0 }),
                identifier: "pair-device-name"
            )
            .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            Text("Shown on your computer when you pair")
                .font(.footnote)
                .foregroundStyle(Palette.quiet)
                .padding(.horizontal, 16)
        }
    }

    // MARK: Connecting

    private var connecting: some View {
        VStack(spacing: 16) {
            ProgressView().controlSize(.large)
            Text(verbatim: "Connecting to \(model.hubHost ?? "the hub")")
                .font(.headline)
                .multilineTextAlignment(.center)
        }
        .frame(maxWidth: .infinity)
        .padding(.top, 48)
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("pair-connecting")
    }

    // MARK: Code

    private func showing(_ code: String) -> some View {
        VStack(alignment: .leading, spacing: 24) {
            VStack(spacing: 8) {
                Text("Pairing code").font(.subheadline).foregroundStyle(Palette.quiet)
                Text(PairViewModel.display(code))
                    .font(.system(size: codeSize, weight: .semibold, design: .monospaced))
                    .minimumScaleFactor(0.5)
                    .lineLimit(1)
                    .speechSpellsOutCharacters()
                    .accessibilityIdentifier("pair-code")
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 24)
            .padding(.horizontal, 16)
            .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
            Text(PairViewModel.confirmSentence).font(.body)
            HStack(spacing: 12) {
                ProgressView()
                Text("Waiting for your computer").font(.body).foregroundStyle(Palette.quiet)
            }
        }
    }

    // MARK: Paired

    private func paired(_ name: String) -> some View {
        VStack(alignment: .leading, spacing: 24) {
            VStack(spacing: 16) {
                ZStack(alignment: .bottomTrailing) {
                    MarkPlate(size: 96)
                    Image(systemName: "checkmark.circle.fill")
                        .font(.system(size: 36))
                        .symbolRenderingMode(.palette)
                        .foregroundStyle(Color.white, Color.green)
                        .background(Circle().fill(Color(.systemGroupedBackground)).padding(-3))
                        .offset(x: 10, y: 10)
                        .accessibilityHidden(true)
                }
                .padding(.bottom, 10)
                Text(verbatim: "Paired with \(name)")
                    .font(.title2.weight(.semibold))
                    .multilineTextAlignment(.center)
                    .accessibilityIdentifier("pair-paired")
                Text("Requests from it will arrive in your inbox.")
                    .font(.body)
                    .foregroundStyle(Palette.quiet)
                    .multilineTextAlignment(.center)
            }
            .frame(maxWidth: .infinity)
            VStack(alignment: .leading, spacing: 8) {
                Text("Try it: on your computer, run").font(.headline)
                CommandChip("ripcord notify \"Hello from Ripcord\"")
            }
            Button("Done") { dismiss() }
                .buttonStyle(.ripcordProminent)
                .accessibilityIdentifier("pair-done")
        }
    }

    // MARK: Failed

    private func failed(_ message: String) -> some View {
        VStack(spacing: 16) {
            Image(systemName: "xmark.octagon.fill")
                .font(.system(size: 44))
                .foregroundStyle(.red)
                .accessibilityHidden(true)
            Text("Not paired").font(.title3.weight(.semibold))
            Text(message)
                .font(.body)
                .multilineTextAlignment(.center)
                .accessibilityIdentifier("pair-error")
            Button("Try again") { Task { await model.reset() } }
                .buttonStyle(.ripcordProminent)
                .accessibilityIdentifier("pair-retry")
        }
        .frame(maxWidth: .infinity)
        .padding(.top, 24)
    }
}
