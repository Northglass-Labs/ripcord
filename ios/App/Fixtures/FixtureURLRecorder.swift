import SwiftUI

#if DEBUG
    /// Holds the last address the app asked to open, for a UI test that checks a link without leaving the app.
    @MainActor @Observable final class FixtureURLRecorder {
        private(set) var lastURL: URL?
        func record(_ url: URL) { lastURL = url }
    }

    private struct RecordingOpenedURLs: ViewModifier {
        @State private var recorder = FixtureURLRecorder()

        func body(content: Content) -> some View {
            content
                .environment(
                    \.openURL,
                    OpenURLAction { url in
                        recorder.record(url)
                        return .handled
                    }
                )
                .overlay(alignment: .top) {
                    // Shown, not hidden, so a UI test can read it. It never takes a touch.
                    Text(recorder.lastURL?.absoluteString ?? "none")
                        .font(.caption2)
                        .accessibilityIdentifier("fixture-opened-url")
                        .allowsHitTesting(false)
                }
        }
    }

    extension View {
        /// With `-RipcordRecordOpenedURLs`, replaces the `openURL` action with one that records the address and shows
        /// it in the text `fixture-opened-url`. Without the argument, the view is unchanged.
        @ViewBuilder func recordingOpenedURLs() -> some View {
            if CommandLine.arguments.contains("-RipcordRecordOpenedURLs") {
                modifier(RecordingOpenedURLs())
            } else {
                self
            }
        }
    }
#else
    extension View {
        func recordingOpenedURLs() -> some View { self }
    }
#endif
