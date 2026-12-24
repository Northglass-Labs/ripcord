import SwiftUI

/// Says to VoiceOver what a sighted person just saw happen.
@MainActor
enum Announce {
    /// A result. The buttons leave the screen as it arrives, and what VoiceOver starts to read next would otherwise talk
    /// over the one sentence that matters, so it goes first.
    static func result(_ text: String) {
        var words = AttributedString(text)
        words.accessibilitySpeechAnnouncementPriority = .high
        AccessibilityNotification.Announcement(words).post()
    }

    /// Another screen took the place of this one without a push. VoiceOver would stay where it was, on a button of a
    /// request that has not been read yet, so it starts over once the new one is drawn.
    static func newScreen() {
        Task {
            try? await Task.sleep(for: .milliseconds(100))
            AccessibilityNotification.ScreenChanged(nil).post()
        }
    }

    /// Something that is under way or was done on request; it may give way to a result.
    static func progress(_ text: String) {
        AccessibilityNotification.Announcement(text).post()
    }
}
