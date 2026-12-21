import Foundation
import Testing
import PhotoCTLCore

// Days the Gregorian calendar has, leap days included.
private let realDays = [
    "2026-09-19", "2024-02-29", "2000-02-29", "2026-01-31",
    "2026-04-30", "2026-12-31", "0001-01-01", "9999-12-31",
]

// Days no calendar has. Left alone, each one moves forward: February 29 in a
// common year becomes March 1, month 13 becomes next February.
private let impossibleDays = [
    "2026-13-45", "0000-00-00", "0000-01-01", "2026-00-10", "2026-01-00",
    "2026-02-29", "1900-02-29", "2026-02-30", "2026-04-31", "2026-06-31",
    "2026-09-31", "2026-11-31", "2026-99-99",
]

// Not a shape this parser reads. The refusal names the shapes it does read.
private let unknownShapes = [
    "2026-1-1", "2026-1-001", "26-01-01", "2026/01/01", "20260101",
    "-001-01-01", "+026-01-01", "2026-01-0a", "not-a-date", "2026-01",
    "2026-01-01T", "2026-09-19  10:30", "2026-09-19 1:30", "2026-09-19 10:30:00",
]

private let realDayTimes = ["2026-09-19 00:00", "2026-09-19 10:30", "2026-09-19 23:59"]

private let impossibleDayTimes = [
    "2026-09-19 24:00", "2026-09-19 10:60", "2026-09-19 99:99",
    "2026-02-29 10:30", "2026-13-45 10:00",
]

private let realStamps = [
    "2026-09-19T10:30:00Z", "2024-02-29T00:00:00Z", "2026-09-19T10:30:00.500Z",
]

private let impossibleStamps = [
    "2026-02-29T00:00:00Z", "2026-02-30T00:00:00Z", "2026-04-31T12:00:00+02:00",
]

private func calendar() -> Calendar {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = .current
    return calendar
}

struct DateParserTests {
    @Test(arguments: realDays)
    func realDaysParseOnBothBounds(_ text: String) throws {
        let start = try DateParser.parse(text, bound: .start)
        let end = try DateParser.parse(text, bound: .end)
        let interval = try #require(calendar().dateInterval(of: .day, for: start))
        #expect(start == interval.start)
        #expect(end == interval.end.addingTimeInterval(-0.001))
        #expect(end > start)
    }

    /// `--until` is inclusive and covers the whole day, fractions of the
    /// last second included.
    @Test func untilCoversTheLastFractionOfASecond() throws {
        let end = try DateParser.parse("2026-09-19", bound: .end)
        let start = try DateParser.parse("2026-09-19", bound: .start)
        let interval = try #require(calendar().dateInterval(of: .day, for: start))
        #expect(interval.end.addingTimeInterval(-0.5) <= end)
        #expect(interval.end > end)
    }

    /// Rows print whole seconds, so `--until` with a photo's own printed time
    /// missed that photo.
    @Test func untilCoversTheWholeSecondARowPrints() throws {
        let taken = Date(timeIntervalSince1970: 1_790_000_000.5)
        let printed = try #require(DateParser.isoString(taken))
        #expect(try DateParser.parse(printed, bound: .end) > taken)
        #expect(try DateParser.parse(printed, bound: .start) < taken)
        #expect(try DateParser.parse("2026-09-19T10:00:00.250Z", bound: .end) == DateParser.parse("2026-09-19T10:00:00.250Z", bound: .start))
    }

    @Test(arguments: impossibleDays)
    func daysThatDoNotExistAreRefusedOnBothBounds(_ text: String) {
        for bound in [DateParser.Bound.start, .end] {
            #expect(throws: PhotoCTLError.invalidArgument("date", "\(text) is not a real date")) {
                try DateParser.parse(text, bound: bound)
            }
        }
    }

    @Test(arguments: unknownShapes)
    func shapesItCannotReadNameTheOnesItCan(_ text: String) {
        #expect(throws: PhotoCTLError.invalidArgument(
            "date", "use YYYY-MM-DD, YYYY-MM-DD HH:MM, or ISO-8601"
        )) {
            try DateParser.parse(text, bound: .start)
        }
    }

    @Test(arguments: ["", "   "])
    func anEmptyValueStaysItsOwnAnswer(_ text: String) {
        #expect(throws: PhotoCTLError.invalidArgument("date", "empty value")) {
            try DateParser.parse(text, bound: .start)
        }
    }

    @Test func aRefusalReadsLikeEveryOtherArgumentError() {
        do {
            _ = try DateParser.parse("2026-02-29", bound: .start)
            Issue.record("expected a refusal")
        } catch let error as PhotoCTLError {
            #expect(error.code == "invalid_argument")
            #expect(error.exitCode == 2)
            #expect(error.message == "Invalid date: 2026-02-29 is not a real date.")
        } catch {
            Issue.record("unexpected \(error)")
        }
    }

    @Test(arguments: [2024, 2000, 2400])
    func leapYearsHaveAFebruary29(_ year: Int) throws {
        _ = try DateParser.parse("\(year)-02-29", bound: .start)
    }

    @Test(arguments: [2026, 1900, 2100])
    func commonYearsDoNot(_ year: Int) {
        #expect(throws: PhotoCTLError.invalidArgument(
            "date", "\(year)-02-29 is not a real date"
        )) {
            try DateParser.parse("\(year)-02-29", bound: .start)
        }
    }

    @Test(arguments: realDayTimes)
    func aDayAndTimeKeepsTheClockItWasGiven(_ text: String) throws {
        let date = try DateParser.parse(text, bound: .start)
        let parts = calendar().dateComponents([.year, .month, .day, .hour, .minute], from: date)
        #expect(parts.year == 2026)
        #expect(parts.month == 9)
        #expect(parts.day == 19)
        let clock = text.suffix(5).split(separator: ":")
        #expect(parts.hour == Int(clock[0]))
        #expect(parts.minute == Int(clock[1]))
    }

    @Test(arguments: impossibleDayTimes)
    func aDayAndTimeRefusesADayOrAClockThatDoesNotExist(_ text: String) {
        #expect(throws: PhotoCTLError.invalidArgument("date", "\(text) is not a real date")) {
            try DateParser.parse(text, bound: .start)
        }
    }

    @Test(arguments: realStamps)
    func isoStampsStillParse(_ text: String) throws {
        _ = try DateParser.parse(text, bound: .start)
    }

    @Test(arguments: impossibleStamps)
    func isoStampsRefuseADayThatDoesNotExist(_ text: String) {
        #expect(throws: PhotoCTLError.invalidArgument("date", "\(text) is not a real date")) {
            try DateParser.parse(text, bound: .start)
        }
    }

    @Test func aRefusedDayNeverBecomesAnotherDay() throws {
        // The whole point: March 1 is a real day, and it is not what
        // `2026-02-29` was asked to mean.
        #expect(throws: PhotoCTLError.self) {
            try DateParser.parse("2026-02-29", bound: .start)
        }
        let march = try DateParser.parse("2026-03-01", bound: .start)
        let february = try DateParser.parse("2026-02-28", bound: .start)
        #expect(march > february)
    }

    /// One formatter is kept between calls. It must write what a new one
    /// would, across the daylight-saving changes a year of dates crosses.
    @Test func theKeptFormatterWritesWhatANewOneWould() {
        let fresh = ISO8601DateFormatter()
        fresh.timeZone = .current
        fresh.formatOptions = [.withInternetDateTime, .withColonSeparatorInTimeZone]
        for step in 0..<400 {
            let date = Date(timeIntervalSince1970: 1_500_000_000 + Double(step) * 86_400 * 7.3)
            #expect(DateParser.isoString(date) == fresh.string(from: date))
        }
        #expect(DateParser.isoString(nil) == nil)
    }

    @Test func daysAgoStillBuildsARange() throws {
        let range = try DateParser.rangeFromDays(7)
        #expect(range.0 < range.1)
        #expect(throws: PhotoCTLError.invalidArgument("days", "expected 1...3650")) {
            try DateParser.rangeFromDays(0)
        }
    }
}
