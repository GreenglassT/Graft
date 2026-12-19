import Foundation

// Day 7 for a free Apple ID's Apple TV app (spec §5.6): when a free profile
// ends, what the Apple TV page says about it, and when Graft signs the app
// again on its own. A profile lasts 7 days, and Xcode makes a new one only
// after the old one has ended, so none of this renews early.

/// The tone of an app's expiry line: normal until the profile ends, amber
/// after.
enum XcodeTVExpiryTone: Equatable {
    case normal
    case amber
}

/// What one Apple TV app row says about its profile: the line, its tone,
/// whether a re-sign is running, and why the last one failed (nil for none).
/// `removed`: its profile ended and the automatic re-sign found the TV
/// without the app (`XcodeTVExpiry.removed` is the line).
struct XcodeTVRowExpiry: Equatable {
    let text: String
    let tone: XcodeTVExpiryTone
    let resigning: Bool
    let message: String?
    var removed = false
}

enum XcodeTVExpiry {
    /// The CLI's own `expiry_text`, for the row: "Expires in N days" ("Expires
    /// in 1 day", "Expires today"), and "Stopped opening. Re-sign to fix."
    /// once the profile has ended. Days count by calendar day in `calendar`'s
    /// time zone, so the row changes as days pass without asking the CLI.
    static func text(expires: Date, now: Date, calendar: Calendar = .current) -> (text: String, tone: XcodeTVExpiryTone) {
        if isExpired(expires, now: now) { return (stopped, .amber) }
        let days = calendar.dateComponents([.day], from: calendar.startOfDay(for: now),
                                           to: calendar.startOfDay(for: expires)).day ?? 0
        switch days {
        case ...0: return ("Expires today", .normal)
        case 1: return ("Expires in 1 day", .normal)
        default: return ("Expires in \(days) days", .normal)
        }
    }

    /// True once `now` is at or past `expires`: the one test automatic
    /// re-sign goes by.
    static func isExpired(_ expires: Date, now: Date) -> Bool { now >= expires }

    static let stopped = "Stopped opening. Re-sign to fix."
    /// In place of `stopped`, in the normal tone, for an app whose profile
    /// ended and that the person deleted from the TV: the automatic re-sign
    /// leaves it alone (`XcodeTVStore.removed`).
    static let removed = "Removed from this Apple TV. Re-sign to put it back."
    static let resignLabel = "Re-sign"

    /// Under the free-signed apps, once.
    static let sevenDayLine = "Free profiles last 7 days. When one ends, Graft re-signs that app the next "
        + "time Graft is open and can reach the TV."

    /// How long the hourly loop sleeps at most, and how long after an expiry
    /// it wakes, and the least it sleeps.
    static let hourly: TimeInterval = 3600
    static let wakeAfterExpiry: TimeInterval = 120
    static let leastSleep: TimeInterval = 30

    /// The loop's next sleep: an hour, or less, to wake 2 minutes after the
    /// earliest expiry whose wake is still ahead of `now`; never under 30 s.
    /// An expiry whose wake has passed was tried, and the hour covers a retry.
    static func nextWake(expiries: [Date], now: Date) -> TimeInterval {
        let ahead = expiries.map { $0.addingTimeInterval(wakeAfterExpiry).timeIntervalSince(now) }.filter { $0 > 0 }
        guard let soonest = ahead.min() else { return hourly }
        return max(leastSleep, min(hourly, soonest))
    }
}
