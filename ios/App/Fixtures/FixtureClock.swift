#if DEBUG
import Foundation

/// `-RipcordFixtureClock HH:MM`: the app's local time reads HH:MM at launch, so the times a screenshot shows agree with
/// a status bar set to that time (the App Store screenshots use 09:41). It moves the time zone, never the clock: ages,
/// countdowns and expiry stay true. Compiled into Debug builds only.
enum FixtureClock {
    /// The hour and minute `-RipcordFixtureClock HH:MM` asks for; nil when absent or not a time.
    static func time(arguments: [String]) -> (hour: Int, minute: Int)? {
        guard let flag = arguments.firstIndex(of: "-RipcordFixtureClock"), arguments.indices.contains(flag + 1) else {
            return nil
        }
        let parts = arguments[flag + 1].split(separator: ":", omittingEmptySubsequences: false)
        guard parts.count == 2, parts.allSatisfy({ $0.count == 2 && $0.allSatisfy { $0.isASCII && $0.isNumber } }),
            let hour = Int(parts[0]), let minute = Int(parts[1]), (0..<24).contains(hour), (0..<60).contains(minute)
        else { return nil }
        return (hour, minute)
    }

    /// A `TZ` value, `GMT+HHMM` or `GMT-HHMM`, in which `date` reads `hour:minute`, its seconds unchanged. The offset
    /// stays within twelve hours of GMT, so the local day can differ from GMT's.
    static func zone(showing hour: Int, _ minute: Int, at date: Date) -> String {
        var gmt = Calendar(identifier: .gregorian)
        gmt.timeZone = TimeZone(secondsFromGMT: 0)!
        let now = gmt.dateComponents([.hour, .minute], from: date)
        var offset = hour * 60 + minute - ((now.hour ?? 0) * 60 + (now.minute ?? 0))
        if offset > 720 { offset -= 1440 } else if offset <= -720 { offset += 1440 }
        let size = abs(offset)
        return "GMT" + (offset < 0 ? "-" : "+") + String(format: "%02d%02d", size / 60, size % 60)
    }

    /// Applies `-RipcordFixtureClock` to this process: the time zone every formatter and calendar uses from then on.
    static func apply(arguments: [String], now: Date = Date()) {
        guard let (hour, minute) = time(arguments: arguments) else { return }
        setenv("TZ", zone(showing: hour, minute, at: now), 1)
        NSTimeZone.resetSystemTimeZone()
    }
}
#endif
