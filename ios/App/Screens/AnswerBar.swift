import RipcordKit
import SwiftUI

/// What the bottom of an approval shows: the decision while a person can still make it, the answer on its way, or what
/// became of the request. Nothing is `done` as approved or denied before the hub has the answer.
enum AnswerStage: Equatable {
    case deciding
    case sending(RequestViewModel.Sending)
    case done(Meaning, String)

    @MainActor
    init(_ model: RequestViewModel, now: UInt64) {
        if let sending = model.sending(now: now) {
            self = .sending(sending)
        } else if let outcome = model.outcome(now: now) {
            self = .done(outcome.meaning, outcome.text)
        } else {
            self = .deciding
        }
    }

    var isDone: Bool {
        if case .done = self { return true }
        return false
    }
}

extension RequestViewModel.Sending {
    /// For the accessibility text sizes, where the whole title would fill the bar.
    fileprivate var shortTitle: String {
        "\(progress == .stopped ? "Not confirmed" : "Sending"): \(action == "approve" ? "Approve" : "Deny")"
    }

    /// The title and what is known about the wait, for VoiceOver.
    fileprivate var spoken: String { [title, detail].compactMap { $0 }.joined(separator: ". ") }
}

/// The bottom of an approval. The buttons, the answer on its way and the receipt share one place, so what a person wants
/// to know next is where the finger just was. At the accessibility sizes it keeps to the buttons or the outcome's own
/// words, so the request stays on screen; the page then carries the sentence that goes with them.
struct AnswerBar: View {
    let model: RequestViewModel
    let stage: AnswerStage
    /// Another request that still waits, once this one needs nothing more.
    let next: InboxItem?
    let answer: (String) -> Void
    let tryNow: () -> Void
    let showNext: (InboxItem) -> Void
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        VStack(spacing: 12) {
            switch stage {
            case .done(let meaning, let text):
                // Above the receipt: a second tap where the buttons were must not open anything.
                // It lies over the burst, whose strokes would otherwise cross its words.
                if let next { NextRequestRow(item: next) { showNext(next) }.zIndex(1) }
                AnswerReceipt(
                    meaning: meaning, title: text, detail: model.outcomeDetail(meaning), bursts: model.hasLanded,
                    announces: model.announces(text)
                )
                // One that bursts brings its own words in: faded with the rest, the burst would be over before it shows.
                .transition(model.hasLanded ? .identity : .swap)
            case .deciding, .sending:
                Group { decision }.transition(.swap)
            }
        }
        .padding(16)
        .frame(maxWidth: .infinity)
        .background(Color(.systemBackground))
        .overlay(alignment: .top) { Divider() }
        .onChange(of: stage) { _, stage in
            if case .sending(let sending) = stage { Announce.progress(sending.spoken) }
        }
    }

    private var sending: RequestViewModel.Sending? {
        if case .sending(let sending) = stage { return sending }
        return nil
    }

    // MARK: Deciding and sending

    @ViewBuilder
    private var decision: some View {
        if sending == nil, let failure = model.message { FailureLine(text: failure, short: model.shortMessage ?? failure) }
        if let line = model.signingLine, !typeSize.isAccessibilitySize, sending?.isLate != true { signing(line) }
        buttons
        if sending?.isLate == true { TryNowButton(run: tryNow) }
    }

    /// Said once, above both buttons, because it holds for both.
    private func signing(_ line: String) -> some View {
        Label(line, systemImage: model.biometrySymbol ?? "lock")
            .font(.footnote)
            .foregroundStyle(Palette.quiet)
            .accessibilityIdentifier("request-signing")
    }

    /// Deny on the left and Approve on the right; stacked with Approve on top at the accessibility sizes. While an answer
    /// is on its way only the button that was pressed stays, across the whole bar.
    @ViewBuilder
    private var buttons: some View {
        if typeSize.isAccessibilitySize {
            if sending?.action != "deny" { button(.approve) }
            if sending?.action != "approve" { button(.deny) }
        } else {
            HStack(spacing: 12) {
                if sending?.action != "approve" { button(.deny) }
                if sending?.action != "deny" { button(.approve) }
            }
        }
    }

    /// The two answers. A word, a symbol and a place tell them apart, and nothing else does (ADR-008).
    private enum Choice: String {
        case approve, deny

        var word: String { self == .approve ? "Approve" : "Deny" }
        var symbol: String { self == .approve ? "checkmark" : "xmark" }
        var hint: String { self == .approve ? "Signs and sends your approval" : "Signs and sends your refusal" }
    }

    /// One of the two buttons. While its own answer is on its way it is a status and no longer a control: it takes no
    /// touches, VoiceOver does not offer it, and it grows over the other button, which fades.
    private func button(_ choice: Choice) -> some View {
        let current: RequestViewModel.Sending? = sending?.action == choice.rawValue ? sending : nil
        let isSending = current != nil
        let title: String = choice == .approve ? model.approveTitle : model.denyTitle
        let label: String = current?.spoken ?? title
        let hint: String = isSending ? "" : choice.hint
        let identifier: String = isSending ? "request-sending" : "request-\(choice.rawValue)"
        return Button {
            answer(choice.rawValue)
        } label: {
            if let current {
                SendingLabel(sending: current).transition(.swap)
            } else {
                Label(choice.word, systemImage: choice.symbol).transition(.swap)
            }
        }
        .buttonStyle(DecisionButtonStyle(isSending: isSending))
        .disabled(model.isDecisionLocked && !isSending)
        .allowsHitTesting(!isSending)
        .accessibilityRemoveTraits(isSending ? .isButton : [])
        .accessibilityLabel(label)
        .accessibilityHint(hint)
        .accessibilityIdentifier(identifier)
        .zIndex(isSending ? 1 : 0)
    }
}

/// The pressed button while its answer is on its way: what is being sent and, once it takes long, what is known about it.
private struct SendingLabel: View {
    let sending: RequestViewModel.Sending
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        if typeSize.isAccessibilitySize {
            Text(sending.shortTitle)
        } else {
            VStack(spacing: 8) {
                HStack(spacing: 8) {
                    if sending.progress == .stopped {
                        Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(Palette.amber)
                    } else {
                        ProgressView().tint(Color.primary)
                    }
                    Text(sending.title)
                }
                if let detail = sending.detail {
                    Text(detail)
                        .font(.subheadline)
                        .foregroundStyle(Palette.quiet)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
    }
}

/// Why an answer did not go out. It stays until the next try, and VoiceOver hears it as it appears.
private struct FailureLine: View {
    let text: String
    let short: String
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            if !typeSize.isAccessibilitySize {
                Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(Palette.amber).accessibilityHidden(true)
            }
            // At the accessibility sizes the bar stays small: one sentence, capped. The page says all of it.
            Text(typeSize.isAccessibilitySize ? short : text)
                .foregroundStyle(.primary)
                .lineLimit(typeSize.isAccessibilitySize ? 3 : nil)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityIdentifier("request-outcome")
        }
        .font(.subheadline)
        .frame(maxWidth: .infinity, alignment: .leading)
        .onAppear { Announce.result(text) }
        .onChange(of: text) { _, new in Announce.result(new) }
    }
}

/// Sends the waiting answer again at once instead of at the next planned try. It says `Trying now` for a moment: without
/// a connection the try ends before anything else on the screen can change, and a dead button would be the last thing a
/// person needs here.
private struct TryNowButton: View {
    let run: () -> Void
    @State private var tries = 0
    @State private var isTrying = false

    var body: some View {
        Button {
            guard !isTrying else { return }
            tries += 1
            run()
        } label: {
            Label(isTrying ? "Trying now" : "Try now", systemImage: "arrow.clockwise")
                .font(.subheadline.weight(.semibold))
                .frame(maxWidth: .infinity)
        }
        .buttonStyle(.bordered)
        .buttonBorderShape(.roundedRectangle(radius: 14))
        .controlSize(.large)
        .tint(.primary)
        .accessibilityIdentifier("request-try-now")
        .sensoryFeedback(.impact(weight: .light), trigger: tries)
        .task(id: tries) {
            guard tries > 0 else { return }
            isTrying = true
            try? await Task.sleep(for: .seconds(2))
            isTrying = false
        }
    }
}

// MARK: What became of it

/// The end of a request, in the place where it was decided: a symbol, the words with the time, and a sentence that says
/// what the hub holds. An answer the hub took while the screen was open lands with a burst, the same one for Approved
/// and Denied (ADR-008); a request opened later shows its receipt without one.
struct AnswerReceipt: View {
    let meaning: Meaning
    let title: String
    let detail: String?
    let bursts: Bool
    /// False for the outcome the screen opened with, which is already on screen.
    let announces: Bool
    @State private var isIn: Bool
    @ScaledMetric(relativeTo: .title) private var symbolSize: CGFloat = 44
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.dynamicTypeSize) private var typeSize

    init(meaning: Meaning, title: String, detail: String?, bursts: Bool, announces: Bool) {
        self.meaning = meaning
        self.title = title
        self.detail = detail
        self.bursts = bursts
        self.announces = announces
        _isIn = State(initialValue: !bursts)
    }

    private var spoken: String { [title, detail].compactMap { $0 }.joined(separator: ". ") }

    var body: some View {
        VStack(spacing: 8) {
            Image(systemName: meaning.symbol)
                .font(.system(size: min(symbolSize, 64)))
                .foregroundStyle(meaning.color)
                // With Reduce Motion the symbol fades in where it is.
                .scaleEffect(isIn || reduceMotion ? 1 : 0.4)
                .opacity(isIn ? 1 : 0)
                .animation(reduceMotion ? Motion.enter : Motion.land, value: isIn)
                .overlay { if bursts { SentBurst() } }
                .accessibilityHidden(true)
            VStack(spacing: 4) {
                Text(title).font(.headline).foregroundStyle(.primary).accessibilityIdentifier("request-state")
                if let detail, !typeSize.isAccessibilitySize {
                    Text(detail).font(.subheadline).foregroundStyle(Palette.quiet)
                        .accessibilityIdentifier("request-receipt")
                }
            }
            .multilineTextAlignment(.center)
            .fixedSize(horizontal: false, vertical: true)
            .opacity(isIn ? 1 : 0)
            .animation(Motion.enter, value: isIn)
        }
        .frame(maxWidth: .infinity)
        .onAppear {
            isIn = true
            if announces { Announce.result(spoken) }
        }
        .onChange(of: spoken) { _, new in Announce.result(new) }
    }
}

/// Another request that still waits. It opens that request and nothing more: moving on is the person's choice, and the
/// request is read before it can be answered.
struct NextRequestRow: View {
    let item: InboxItem
    let show: () -> Void
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        let title = RowPresentation(item).title
        let now = UInt64(max(0, Date().timeIntervalSince1970))
        Button(action: show) {
            row(title)
                .foregroundStyle(.primary)
                .multilineTextAlignment(.leading)
                .padding(12)
                .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                .background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                .contentShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Also waiting for you, \(title)")
        .accessibilityValue(WaitingCard.timeLeft(item.record.expiresAt, now: now))
        .accessibilityHint("Opens that request")
        .accessibilityIdentifier("request-next")
    }

    @ViewBuilder
    private func row(_ title: String) -> some View {
        if typeSize.isAccessibilitySize {
            // Only its name here, so the receipt and the request stay on screen.
            Text(verbatim: "Next: \(title)").exact().font(.subheadline.weight(.semibold)).lineLimit(2)
                .fixedSize(horizontal: false, vertical: true)
        } else {
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Also waiting for you").font(.caption).foregroundStyle(Palette.quiet)
                    Text(verbatim: title).exact().font(.subheadline.weight(.semibold)).lineLimit(2)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 0)
                CountdownPill(expiresAt: item.record.expiresAt)
                RowChevron()
            }
        }
    }
}
