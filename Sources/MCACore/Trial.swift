import Foundation

/// A local three-month Pro trial. The app is offline, so the start is stored
/// in `config.json` and the end is three calendar months later. This is a
/// product trial, not a security boundary: deleting the config resets it.
public enum Trial {
    public static let months = 3

    public static func startMillis(now: Date = Date()) -> Int64 {
        Int64((now.timeIntervalSince1970 * 1000).rounded())
    }

    public static func startDate(millis: Int64?) -> Date? {
        guard let millis, millis > 0 else { return nil }
        return Date(timeIntervalSince1970: Double(millis) / 1000)
    }

    public static func endDate(
        millis: Int64?,
        calendar: Calendar = .current
    ) -> Date? {
        guard let start = startDate(millis: millis) else { return nil }
        return calendar.date(byAdding: .month, value: months, to: start)
    }

    public static func isActive(
        millis: Int64?,
        now: Date = Date(),
        calendar: Calendar = .current
    ) -> Bool {
        guard let start = startDate(millis: millis),
              let end = endDate(millis: millis, calendar: calendar)
        else { return false }
        return now >= start && now < end
    }

    public static func daysRemaining(
        millis: Int64?,
        now: Date = Date(),
        calendar: Calendar = .current
    ) -> Int {
        guard let end = endDate(millis: millis, calendar: calendar), now < end else { return 0 }
        let days = calendar.dateComponents([.day], from: now, to: end).day ?? 0
        return max(0, days)
    }
}
