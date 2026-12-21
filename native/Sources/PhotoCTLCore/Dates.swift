import Foundation

public enum DateParser {
    public enum Bound: Sendable {
        case start
        case end
    }

    public static func parse(_ raw: String, bound: Bound) throws -> Date {
        let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if text.isEmpty {
            throw PhotoCTLError.invalidArgument("date", "empty value")
        }
        if let date = try parseDay(text, bound: bound) { return date }
        if let date = try parseDayTime(text) { return date }
        if let date = try parseISO(text) {
            // Rows print whole seconds, so `--until` covers the second it names, as it does a day.
            return bound == .end && !text.contains(".") ? date.addingTimeInterval(0.999) : date
        }
        throw PhotoCTLError.invalidArgument(
            "date",
            "use YYYY-MM-DD, YYYY-MM-DD HH:MM, or ISO-8601"
        )
    }

    public static func rangeFromDays(_ days: Int, now: Date = Date()) throws -> (Date, Date) {
        guard days > 0, days <= 3650 else {
            throw PhotoCTLError.invalidArgument("days", "expected 1...3650")
        }
        let calendar = gregorian
        guard let start = calendar.date(byAdding: .day, value: -days, to: calendar.startOfDay(for: now)) else {
            throw PhotoCTLError.invalidArgument("days", "could not compute range")
        }
        return (start, now)
    }

    /// A date as ISO-8601 in the Mac's current time zone.
    ///
    /// Building an `ISO8601DateFormatter` costs far more than using one, and
    /// every row carries three dates, so one formatter is kept and rebuilt
    /// only when the Mac's time zone changes under a long-lived host.
    public static func isoString(_ date: Date?) -> String? {
        guard let date else { return nil }
        let zone = TimeZone.current
        isoLock.lock()
        defer { isoLock.unlock() }
        if isoFormatter?.timeZone != zone {
            let formatter = ISO8601DateFormatter()
            formatter.timeZone = zone
            formatter.formatOptions = [.withInternetDateTime, .withColonSeparatorInTimeZone]
            isoFormatter = formatter
        }
        return isoFormatter?.string(from: date)
    }

    private static let isoLock = NSLock()
    nonisolated(unsafe) private static var isoFormatter: ISO8601DateFormatter?

    // A written date fails in two different ways, and they do not deserve the
    // same answer. `2026-1-1` is the wrong shape: a later parser may still
    // recognise it, so the shape checks return nil and `parse` moves on.
    // `2026-02-29` is the right shape and still not a day that exists. Left to
    // itself, Calendar rolls it forward to March 1 and returns a date nobody
    // asked for, so a day like that is refused here instead.

    private static func parseDay(_ text: String, bound: Bound) throws -> Date? {
        guard let fields = dayFields(text[...]) else { return nil }
        let start = try startOfDay(fields, text: text)
        switch bound {
        case .start:
            return start
        case .end:
            return endOfDay(start)
        }
    }

    private static func parseDayTime(_ text: String) throws -> Date? {
        let pieces = text.split(separator: " ", omittingEmptySubsequences: false)
        guard pieces.count == 2,
              let fields = dayFields(pieces[0]),
              let clock = clockFields(pieces[1])
        else { return nil }
        guard clock.hour <= 23, clock.minute <= 59 else {
            throw notARealDate(text)
        }
        let start = try startOfDay(fields, text: text)
        guard let date = gregorian.date(
            bySettingHour: clock.hour, minute: clock.minute, second: 0, of: start
        ) else {
            throw notARealDate(text)
        }
        return date
    }

    private static func parseISO(_ text: String) throws -> Date? {
        let fractional = ISO8601DateFormatter()
        fractional.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        let basic = ISO8601DateFormatter()
        basic.formatOptions = [.withInternetDateTime]
        guard let date = fractional.date(from: text) ?? basic.date(from: text) else { return nil }
        // The formatter refuses month 13 and hour 25, but it rolls February 30
        // forward to March 2 exactly as Calendar does. An ISO-8601 stamp carries
        // its own offset, so the day to check is the one written in the text.
        guard let fields = dayFields(text.prefix(10)), isRealDay(fields) else {
            throw notARealDate(text)
        }
        return date
    }

    private static var gregorian: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .current
        return calendar
    }

    private typealias DayFields = (year: Int, month: Int, day: Int)

    /// `YYYY-MM-DD`, exactly: four ASCII digits, then two, then two. Anything
    /// else is a different shape rather than a day that does not exist, so it
    /// reads as nil.
    private static func dayFields(_ text: Substring) -> DayFields? {
        let parts = text.split(separator: "-", omittingEmptySubsequences: false)
        guard parts.count == 3,
              let year = digits(parts[0], count: 4),
              let month = digits(parts[1], count: 2),
              let day = digits(parts[2], count: 2)
        else { return nil }
        return (year, month, day)
    }

    /// `HH:MM`, exactly two ASCII digits each. The range belongs to the caller,
    /// which can say that the time itself does not exist.
    private static func clockFields(_ text: Substring) -> (hour: Int, minute: Int)? {
        let parts = text.split(separator: ":", omittingEmptySubsequences: false)
        guard parts.count == 2,
              let hour = digits(parts[0], count: 2),
              let minute = digits(parts[1], count: 2)
        else { return nil }
        return (hour, minute)
    }

    private static func digits(_ text: Substring, count: Int) -> Int? {
        guard text.count == count, text.allSatisfy({ $0.isASCII && $0.isNumber }) else { return nil }
        return Int(text)
    }

    /// The Gregorian calendar's own answer, which needs no time zone: April has
    /// 30 days, and February has 29 only in a leap year.
    private static func isRealDay(_ fields: DayFields) -> Bool {
        guard fields.year >= 1, (1...12).contains(fields.month) else { return false }
        return (1...daysInMonth(fields.month, year: fields.year)).contains(fields.day)
    }

    private static func daysInMonth(_ month: Int, year: Int) -> Int {
        switch month {
        case 1, 3, 5, 7, 8, 10, 12: return 31
        case 4, 6, 9, 11: return 30
        case 2: return isLeapYear(year) ? 29 : 28
        default: return 0
        }
    }

    private static func isLeapYear(_ year: Int) -> Bool {
        if year % 400 == 0 { return true }
        if year % 100 == 0 { return false }
        return year % 4 == 0
    }

    private static func startOfDay(_ fields: DayFields, text: String) throws -> Date {
        guard isRealDay(fields) else { throw notARealDate(text) }
        let calendar = gregorian
        guard let date = calendar.date(from: DateComponents(
            timeZone: calendar.timeZone, year: fields.year, month: fields.month, day: fields.day
        )) else {
            throw notARealDate(text)
        }
        return date
    }

    /// The last millisecond of the day a date falls in, whatever that day is
    /// long: a day that loses an hour to daylight saving still ends on
    /// itself. The bound is inclusive, and Photos keeps fractions of a
    /// second, so ending a whole second early missed a photo taken at
    /// 23:59:59.5.
    private static func endOfDay(_ start: Date) -> Date {
        let calendar = gregorian
        guard let interval = calendar.dateInterval(of: .day, for: start) else { return start }
        return interval.end.addingTimeInterval(-0.001)
    }

    private static func notARealDate(_ text: String) -> PhotoCTLError {
        PhotoCTLError.invalidArgument("date", "\(text) is not a real date")
    }

}
