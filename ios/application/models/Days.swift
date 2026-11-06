import Foundation

/// Days as every shell writes them (docs/01-deappje/07-shells.md, "What
/// every shell writes the same"): a day is its midnight in UTC, whatever
/// zone the person is in, so it is the same day for every member. An
/// all-day event runs from the midnight of its first day to the midnight
/// after its last; a todo's due date and an expense's date are their day's
/// midnight.
public enum Days {
    /// The calendar a UTC midnight is a day of.
    public static let utc: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC") ?? .gmt
        return calendar
    }()

    /// The UTC midnight of the day `date` falls on in the person's
    /// calendar, `daysLater` days on, in milliseconds.
    public static func utcMidnight(of date: Date, in calendar: Calendar, daysLater: Int = 0) -> Int64 {
        let parts = calendar.dateComponents([.year, .month, .day], from: date)
        let midnight = utc.date(from: parts) ?? date
        let moved = utc.date(byAdding: .day, value: daysLater, to: midnight) ?? midnight
        return Int64(moved.timeIntervalSince1970 * 1000)
    }

    /// The start, in the person's calendar, of the day a UTC midnight
    /// names: what a date picker shows for it.
    public static func localDate(ofUtcDay ms: Int64, in calendar: Calendar) -> Date {
        let moment = Date(timeIntervalSince1970: Double(ms) / 1000)
        return calendar.date(from: utc.dateComponents([.year, .month, .day], from: moment)) ?? moment
    }

    /// A day as the core's calendar takes it: `YYYY-MM-DD`, of the day
    /// `date` falls on in the person's calendar.
    public static func name(of date: Date, in calendar: Calendar) -> String {
        let parts = calendar.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", parts.year ?? 0, parts.month ?? 0, parts.day ?? 0)
    }

    /// The start, in the person's calendar, of a day the core named
    /// (`YYYY-MM-DD`).
    public static func localDate(named day: String, in calendar: Calendar) -> Date? {
        let parts = day.split(separator: "-").compactMap { Int($0) }
        guard parts.count == 3 else { return nil }
        return calendar.date(from: DateComponents(year: parts[0], month: parts[1], day: parts[2]))
    }

    /// A UTC midnight as a date to read: day, month, year.
    public static func text(_ ms: Int64) -> String {
        var style = Date.FormatStyle.dateTime.day().month().year()
        style.timeZone = utc.timeZone
        return Date(timeIntervalSince1970: Double(ms) / 1000).formatted(style)
    }
}
