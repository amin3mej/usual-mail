import Foundation
import Testing

@testable import UsualMailUI

/// When a mail goes out: the clock's choices, where choosing a time starts, and a planned time in words.
struct SendTimeTests {
    static let berlin: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Europe/Berlin")!
        return calendar
    }()

    /// A moment in Berlin; 16 November 2026 is a Monday.
    static func at(_ day: Int, _ hour: Int, _ minute: Int = 0) -> Date {
        berlin.date(from: DateComponents(year: 2026, month: 11, day: day, hour: hour, minute: minute))!
    }

    private func titles(_ now: Date, planned: Date? = nil, twelveHour: Bool = false) -> [String] {
        SendTime.choices(now: now, planned: planned, calendar: Self.berlin, twelveHour: twelveHour).map(\.title)
    }

    @Test func thisEveningTomorrowAndMonday() {
        let choices = SendTime.choices(now: Self.at(18, 10, 30), calendar: Self.berlin, twelveHour: false)
        #expect(choices.map(\.title) == ["Later today, 18:00", "Tomorrow, 08:00", "Monday, 08:00"])
        #expect(choices.map(\.at) == [Self.at(18, 18), Self.at(19, 8), Self.at(23, 8)])
        #expect(titles(Self.at(18, 10), twelveHour: true).first == "Later today, 6:00 pm")
        // On a Monday, the next one.
        #expect(
            SendTime.choices(now: Self.at(16, 10), calendar: Self.berlin, twelveHour: false).last?.at == Self.at(23, 8))
    }

    @Test func noEveningAnHourBeforeItAndNoMondayTwice() {
        #expect(titles(Self.at(18, 17)) == ["Tomorrow, 08:00", "Monday, 08:00"])
        #expect(titles(Self.at(18, 16, 59)).first == "Later today, 18:00")
        // On a Sunday tomorrow is Monday.
        #expect(titles(Self.at(22, 20)) == ["Tomorrow, 08:00"])
    }

    @Test func whatItWasPlannedForComesFirstWhileItIsAhead() {
        let now = Self.at(18, 20)
        #expect(titles(now, planned: Self.at(20, 9)).first == "As planned, Fri at 09:00")
        #expect(titles(now, planned: Self.at(18, 19)) == ["Tomorrow, 08:00", "Monday, 08:00"])
        // Planned for one of the choices: once, as planned.
        #expect(titles(now, planned: Self.at(19, 8)) == ["As planned, tomorrow at 08:00", "Monday, 08:00"])
    }

    @Test func choosingStartsAtTheNextHourButOneOrInTheMorning() {
        #expect(SendTime.start(now: Self.at(18, 10, 30), calendar: Self.berlin) == Self.at(18, 12))
        #expect(SendTime.start(now: Self.at(18, 18, 59), calendar: Self.berlin) == Self.at(18, 20))
        #expect(SendTime.start(now: Self.at(18, 22, 38), calendar: Self.berlin) == Self.at(19, 8))
        #expect(SendTime.start(now: Self.at(18, 3), calendar: Self.berlin) == Self.at(18, 8))
    }

    @Test func aPlannedTimeIsSaidAsAPersonWould() {
        func words(_ date: Date, twelveHour: Bool = false) -> String {
            SendWords.day(date, now: Self.at(18, 10), timeZone: Self.berlin.timeZone, twelveHour: twelveHour)
        }
        #expect(words(Self.at(18, 18)) == "today at 18:00")
        #expect(words(Self.at(19, 8)) == "tomorrow at 08:00")
        #expect(words(Self.at(23, 8)) == "Mon at 08:00")
        #expect(words(Self.at(24, 8)) == "Tue at 08:00")
        #expect(words(Self.at(25, 9)) == "25 Nov at 09:00")
        #expect(words(Self.at(18, 18), twelveHour: true) == "today at 6:00 pm")
    }
}
