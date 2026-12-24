import SwiftUI

/// The app's few movements, in one place, so everything that moves belongs together. Nothing waits for any of them: a
/// button acts on the tap, never on the end of an animation.
enum Motion {
    /// One thing takes another's place: the buttons and the receipt, an open and a closed state.
    static var change: Animation { .easeInOut(duration: 0.2) }
    /// A small mark fades in or out, as `Copied` does.
    static var fade: Animation { .easeInOut(duration: 0.15) }
    /// A button gives under the finger.
    static var press: Animation { .easeOut(duration: 0.12) }
    /// And comes back when the finger leaves.
    static var release: Animation { .spring(response: 0.3, dampingFraction: 0.7) }
    /// Words leave, and `enter` brings the ones that take their place: the old ones are gone before the new ones show, so
    /// they are never read as one.
    static var leave: Animation { .easeOut(duration: 0.08) }
    static var enter: Animation { .easeOut(duration: 0.18).delay(0.08) }
    /// The receipt's symbol lands where the old words were.
    static var land: Animation { .spring(response: 0.35, dampingFraction: 0.6).delay(0.08) }
    /// The burst that goes with it: most of its way at once, then a soft end.
    static var burst: Animation { .timingCurve(0.2, 0.7, 0.3, 1, duration: 0.75).delay(0.08) }
}

extension AnyTransition {
    /// Words take the place of other words.
    static var swap: AnyTransition {
        .asymmetric(insertion: .opacity.animation(Motion.enter), removal: .opacity.animation(Motion.leave))
    }
}
