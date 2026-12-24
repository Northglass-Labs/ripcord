import Foundation
import Testing

@testable import Ripcord

@Suite struct FirstRunTests {
    private func freshDefaults() -> UserDefaults {
        let suite = "ripcord.firstrun.test.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defaults.removePersistentDomain(forName: suite)
        return defaults
    }

    @Test func shows_only_before_completion_and_without_pairings() {
        let defaults = freshDefaults()
        #expect(FirstRun.shouldShow(defaults: defaults, hasPairings: false))
        #expect(!FirstRun.shouldShow(defaults: defaults, hasPairings: true))
        FirstRun.complete(defaults: defaults)
        #expect(!FirstRun.shouldShow(defaults: defaults, hasPairings: false))
        #expect(!FirstRun.shouldShow(defaults: defaults, hasPairings: true))
    }

    @Test func the_answer_row_follows_the_device() {
        for (biometry, name) in [
            (BiometryKind.faceID, "Face ID"), (.touchID, "Touch ID"), (.opticID, "Optic ID"), (.none, "Face ID or Touch ID"),
        ] {
            #expect(
                FirstRun.answerDetail(for: biometry)
                    == "Each answer is signed on this iPhone. Critical requests also ask for \(name).")
        }
    }
}
