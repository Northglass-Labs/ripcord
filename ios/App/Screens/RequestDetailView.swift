import RipcordCore
import RipcordKit
import SwiftUI

/// One request: what it asks, who signed it and, at the bottom, the decision or what became of it.
struct RequestDetailView: View {
    let app: AppModel
    let inbox: InboxViewModel
    @State private var model: RequestViewModel
    /// The second this screen shows; `follow` moves it on.
    @State private var now = currentSecond()
    /// The extra try a person asked for while an answer was on its way.
    @State private var extraTry: Task<Void, Never>?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.dynamicTypeSize) private var typeSize

    init(app: AppModel, item: InboxItem, inbox: InboxViewModel) {
        self.app = app
        self.inbox = inbox
        _model = State(initialValue: app.makeRequestViewModel(item))
    }

    var body: some View {
        let stage = AnswerStage(model, now: now)
        screen(stage)
            .background(Color(.systemGroupedBackground))
            .navigationTitle(model.isBlocked ? "Blocked" : "Request")
            .navigationBarTitleDisplayMode(.inline)
            .animation(change(to: stage), value: stage)
            .modifier(RequestFeedback(model: model))
            .onChange(of: inboxRecord) { _, record in
                if let record { model.adopt(record) }
            }
            .onChange(of: model.state) { _, _ in Task { await inbox.refresh() } }
            // Nothing tries a stored answer again at that moment, and the hub knows how the request ended.
            .onChange(of: model.isExpired(now: now)) { _, isOver in
                if isOver, model.state == .answering { Task { await inbox.refresh() } }
            }
            // Not `scenePhase`: Face ID makes the scene inactive too, and only a real absence is worth asking the hubs.
            .onReceive(NotificationCenter.default.publisher(for: UIApplication.willEnterForegroundNotification)) { _ in
                Task { await catchUp() }
            }
            .task {
                AnswerNotice.clear(model.item.id)
                await follow()
            }
            .onDisappear { extraTry?.cancel() }
    }

    private var inboxRecord: CardRecord? { inbox.items.first { $0.id == model.item.id }?.record }

    /// The bar changes in one calm movement. When the time is up the buttons go at once: fading, they would still look
    /// like an offer.
    private func change(to stage: AnswerStage) -> Animation? {
        if reduceMotion { return nil }
        if case .done(.expired, _) = stage { return nil }
        return Motion.change
    }

    // MARK: Following the request

    /// Keeps the time. While an answer is on its way it also looks once a second at what this phone has stored: that is
    /// how the screen learns that the answer is signed and kept, and that another try of it got through.
    private func follow() async {
        while !Task.isCancelled {
            do { try await Task.sleep(for: .seconds(1)) } catch { return }
            now = currentSecond()
            if model.isSending { await inbox.showStored() }
        }
    }

    /// Back from another app, the request may have been answered elsewhere, withdrawn or have run out: first what this
    /// phone has stored, then what the hubs say.
    private func catchUp() async {
        now = currentSecond()
        AnswerNotice.clear(model.item.id)
        await inbox.showStored()
        await inbox.refresh()
    }

    private func answer(_ action: String) {
        Task { await model.answer(action) }
    }

    /// Posts the stored answer again at once: as an answer of its own or, while the first one waits between two tries,
    /// beside it.
    private func tryNow() {
        guard model.isAnswering else {
            Task { await model.tryAgain() }
            return
        }
        extraTry?.cancel()
        extraTry = Task {
            await app.resumePending()
            await inbox.showStored()
        }
    }

    // MARK: The page

    /// One page for every kind of record, so a request never opens on a blank screen.
    @ViewBuilder
    private func screen(_ stage: AnswerStage) -> some View {
        switch model.content {
        case .blocked:
            ScrollView { BlockedRequestView(reason: model.item.record.blockedReason).padding(16) }
        case .card(let card):
            // A stack, not a safe-area inset: the scrolling content ends at the bar instead of passing under it.
            VStack(spacing: 0) {
                ScrollView { content(card, stage).padding(16) }
                if card.kind == .approval {
                    AnswerBar(
                        model: model, stage: stage,
                        next: stage.isDone ? inbox.next(after: model.item.id, now: now) : nil,
                        answer: answer, tryNow: tryNow, showNext: { app.show(itemID: $0.id) }
                    )
                    // Measured before the page, which scrolls: offered half of the screen first, the bar would cut its
                    // own words at the largest text sizes.
                    .layoutPriority(1)
                }
            }
        case .unreadable:
            ScrollView {
                UnreadableRequestView(rows: [("Hub", model.hubHost), ("Request ID", model.item.record.requestID)])
                    .padding(16)
            }
        }
    }

    private func content(_ card: Card, _ stage: AnswerStage) -> some View {
        VStack(alignment: .leading, spacing: 16) {
            RequestHeader(
                meaning: card.kind == .notice ? .notice : Meaning.severity(card.severity),
                title: VisibleText.line(card.title), sender: model.item.senderName,
                receivedAt: model.item.record.receivedAt,
                expiresAt: StateWord.isOpen(model.state) && !stage.isDone ? model.item.record.expiresAt : nil)
            if typeSize.isAccessibilitySize, let sentence = barSentence(stage) {
                Text(sentence).font(.footnote).foregroundStyle(.primary).fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier(stage.isDone ? "request-receipt" : "request-note")
            }
            if let body = card.body.map(VisibleText.body) { RequestBody(body) }
            if !card.fields.isEmpty { FieldsCard(fields: card.fields) }
            // At accessibility sizes the plain-text signature line comes last: the page runs past the screen there, and
            // the audit fails a disclosure control cut by the edge but not a line of text.
            if typeSize.isAccessibilitySize {
                details(card)
                VerificationLine(sender: model.item.senderName)
            } else {
                VerificationLine(sender: model.item.senderName)
                details(card)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    /// The sentence that goes with the bar. At the accessibility sizes the bar has no room for it, so it stands under the
    /// header.
    private func barSentence(_ stage: AnswerStage) -> String? {
        stage == .deciding ? (model.message ?? model.signingLine) : model.barDetail(now: now)
    }

    private func details(_ card: Card) -> some View {
        RequestDetails(
            rows: [
                ("Sent", Date(timeIntervalSince1970: TimeInterval(card.createdAt)).formatted(date: .abbreviated, time: .standard)),
                ("Arrival", model.arrivalText),
                ("Hub", model.hubHost),
                ("Request ID", model.item.record.requestID),
            ], copying: ["Hub", "Request ID"])
    }
}

/// Now in whole seconds, as the cards count time.
private func currentSecond() -> UInt64 { UInt64(max(0, Date().timeIntervalSince1970)) }

/// What the phone taps: the press at once and the same for both answers, then how the answer ended, success only once the
/// hub has it.
private struct RequestFeedback: ViewModifier {
    let model: RequestViewModel

    func body(content: Content) -> some View {
        content
            .sensoryFeedback(.impact(weight: .medium), trigger: model.isAnswering) { _, isAnswering in isAnswering }
            .sensoryFeedback(trigger: model.ending) { _, ending in
                switch ending {
                case .landed: .success
                case .tooLate: .warning
                case .failed: .error
                case nil: nil
                }
            }
    }
}
