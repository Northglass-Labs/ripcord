import SwiftUI

/// The moment an answer lands: a soft ring and twelve strokes fly out of the receipt's symbol. It is drawn in the label
/// colour and is the same for Approved and Denied, so it marks that the hub has the answer and never which answer is the
/// better one (ADR-008). Only an answer the hub has accepted may show it: before that it would be a lie.
///
/// It plays once, when it appears. It takes no touches, no room in the layout and no VoiceOver focus. With Reduce Motion
/// a still ring fades in and out instead.
struct SentBurst: View {
    @State private var progress: CGFloat = 0
    @State private var ringOpacity = 0.0
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        ZStack {
            if reduceMotion {
                Circle().stroke(Color.primary, lineWidth: 2).frame(width: 88, height: 88).opacity(ringOpacity)
            } else {
                BurstShape(part: .ring, progress: progress).fill(Color.primary.opacity(0.2))
                BurstShape(part: .strokes, progress: progress).fill(Color.primary)
            }
        }
        .frame(width: BurstShape.side, height: BurstShape.side)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
        .task { await play() }
    }

    private func play() async {
        guard reduceMotion else {
            withAnimation(Motion.burst) { progress = 1 }
            return
        }
        withAnimation(.easeOut(duration: 0.15)) { ringOpacity = 1 }
        try? await Task.sleep(for: .milliseconds(750))
        withAnimation(.easeIn(duration: 0.25)) { ringOpacity = 0 }
    }
}

/// The ring or the strokes at one moment: `progress` runs from 0 to 1, and at both ends there is nothing to see.
struct BurstShape: Shape {
    enum Part: CaseIterable { case ring, strokes }

    /// The square it needs around the receipt's symbol.
    static let side: CGFloat = 208

    let part: Part
    var progress: CGFloat

    var animatableData: CGFloat {
        get { progress }
        set { progress = newValue }
    }

    func path(in rect: CGRect) -> Path {
        guard progress > 0, progress < 1 else { return Path() }
        let centre = CGPoint(x: rect.midX, y: rect.midY)
        return part == .ring ? ring(centre) : strokes(centre)
    }

    /// It grows from the symbol's edge and thins to nothing.
    private func ring(_ centre: CGPoint) -> Path {
        let radius = 26 + 50 * progress
        let circle = CGRect(x: centre.x - radius, y: centre.y - radius, width: radius * 2, height: radius * 2)
        return Path(ellipseIn: circle).strokedPath(StrokeStyle(lineWidth: 14 * (1 - progress)))
    }

    /// Each stroke's head runs ahead and its tail catches up, so it flies out, shortens and is gone. It keeps its weight
    /// until near the end, or the eye would miss it. Every other one flies further.
    private func strokes(_ centre: CGPoint) -> Path {
        var path = Path()
        let width = 5 * (1 - pow(progress, 3))
        for step in 0..<12 {
            let reach: CGFloat = step.isMultiple(of: 2) ? 66 : 48
            let head = 34 + reach * progress
            let tail = 34 + reach * pow(progress, 2.5)
            let angle = CGFloat(step) * .pi / 6
            let direction = CGPoint(x: cos(angle), y: sin(angle))
            var stroke = Path()
            stroke.move(to: CGPoint(x: centre.x + direction.x * tail, y: centre.y + direction.y * tail))
            stroke.addLine(to: CGPoint(x: centre.x + direction.x * head, y: centre.y + direction.y * head))
            path.addPath(stroke.strokedPath(StrokeStyle(lineWidth: width, lineCap: .round)))
        }
        return path
    }
}
