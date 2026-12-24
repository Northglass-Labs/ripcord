#if DEBUG
import Foundation

/// A named app state the UI tests (and a developer) can open without a hub: `-RipcordFixture <name>`.
/// Compiled into Debug builds only.
enum FixtureScenario: String, CaseIterable {
    case firstRun = "first-run"
    case empty
    case emptyUnpaired = "empty-unpaired"
    case inboxMixed = "inbox-mixed"
    case inboxMany = "inbox-many"
    case notificationsOff = "notifications-off"
    case requestWarning = "request-warning"
    case requestCritical = "request-critical"
    case requestNotice = "request-notice"
    case requestApproved = "request-approved"
    case requestBlocked = "request-blocked"
    case requestLong = "request-long"
    case requestCommand = "request-command"
    case requestExpiring = "request-expiring"
    case requestCold = "request-cold"
    case requestMissing = "request-missing"
    case pairStart = "pair-start"
    case pairCode = "pair-code"
    case pairPaired = "pair-paired"
    case pairFailed = "pair-failed"
    case settingsPaired = "settings-paired"

    /// The scenario named by `-RipcordFixture <name>` in `arguments`; nil when absent or unknown.
    static func from(arguments: [String]) -> FixtureScenario? {
        guard let flag = arguments.firstIndex(of: "-RipcordFixture"), arguments.indices.contains(flag + 1) else {
            return nil
        }
        return FixtureScenario(rawValue: arguments[flag + 1])
    }

    /// The biometry `-RipcordFixtureBiometry faceID|touchID|opticID|none` asks for, so a screenshot uses a real
    /// iPhone's words (a simulator has no enrolled Face ID); nil when absent or unknown.
    static func biometry(arguments: [String]) -> BiometryKind? {
        guard let flag = arguments.firstIndex(of: "-RipcordFixtureBiometry"), arguments.indices.contains(flag + 1) else {
            return nil
        }
        switch arguments[flag + 1] {
        case "faceID": return .faceID
        case "touchID": return .touchID
        case "opticID": return .opticID
        case "none": return BiometryKind.none
        default: return nil
        }
    }

    /// True with `-RipcordFixtureNotifications off`: the scenario runs with notifications turned off, whatever it is.
    static func forcesNotificationsOff(arguments: [String]) -> Bool {
        guard let flag = arguments.firstIndex(of: "-RipcordFixtureNotifications"), arguments.indices.contains(flag + 1)
        else { return false }
        return arguments[flag + 1] == "off"
    }

    /// The settings `-RipcordFixtureNotifications timeSensitive,sounds` turns off while notifications stay allowed.
    static func notificationGaps(arguments: [String]) -> [NotificationGap] {
        guard let flag = arguments.firstIndex(of: "-RipcordFixtureNotifications"), arguments.indices.contains(flag + 1)
        else { return [] }
        return arguments[flag + 1].split(separator: ",").compactMap { NotificationGap(rawValue: String($0)) }
    }
}
#endif
