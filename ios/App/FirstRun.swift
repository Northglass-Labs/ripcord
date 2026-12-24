import Foundation

/// The first-run experience's memory: shown once, until finished or skipped, and never when something is paired.
enum FirstRun {
    static let key = "ripcord.firstRunComplete"

    static func shouldShow(defaults: UserDefaults, hasPairings: Bool) -> Bool {
        !hasPairings && !defaults.bool(forKey: key)
    }

    static func complete(defaults: UserDefaults) {
        defaults.set(true, forKey: key)
    }

    /// What the welcome row says about answering, for the biometry this iPhone has.
    static func answerDetail(for biometry: BiometryKind) -> String {
        "Each answer is signed on this iPhone. Critical requests also ask for \(biometry.name)."
    }
}
