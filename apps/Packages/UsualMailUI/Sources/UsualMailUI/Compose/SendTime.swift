import Foundation

/// When a mail goes out instead of now: the choices behind the clock.
struct SendTime: Identifiable, Equatable {
    let title: String
    let at: Date

    var id: String { "\(title)\(at.timeIntervalSince1970)" }

    /// The time it was planned for before it was taken back, while that is still ahead; this evening, while it is more
    /// than an hour away; tomorrow morning; Monday morning, unless that is tomorrow.
    static func choices(
        now: Date, planned: Date? = nil, calendar: Calendar = .current, twelveHour: Bool
    ) -> [SendTime] {
        let today = calendar.startOfDay(for: now)
        func at(_ hour: Int, daysAhead: Int) -> Date? {
            calendar.date(byAdding: .day, value: daysAhead, to: today)
                .flatMap { calendar.date(bySettingHour: hour, minute: 0, second: 0, of: $0) }
        }
        func clock(_ date: Date) -> String { ClockTime(date, in: calendar.timeZone).words(twelveHour: twelveHour) }
        var choices: [SendTime] = []
        if let planned, planned > now {
            let words = SendWords.day(planned, now: now, timeZone: calendar.timeZone, twelveHour: twelveHour)
            choices.append(SendTime(title: "As planned, \(words)", at: planned))
        }
        if let evening = at(18, daysAhead: 0), evening.timeIntervalSince(now) > 3600 {
            choices.append(SendTime(title: "Later today, \(clock(evening))", at: evening))
        }
        if let morning = at(8, daysAhead: 1) {
            choices.append(SendTime(title: "Tomorrow, \(clock(morning))", at: morning))
        }
        let weekday = calendar.component(.weekday, from: now)  // 1 is Sunday, 2 Monday
        if weekday != 1, let monday = at(8, daysAhead: weekday == 2 ? 7 : 9 - weekday) {
            choices.append(SendTime(title: "Monday, \(clock(monday))", at: monday))
        }
        var seen: Set<Date> = []
        return choices.filter { seen.insert($0.at).inserted }
    }

    /// The furthest ahead a mail can be planned (`SEND_LATER_MAX_DAYS` in core).
    static let furthest: TimeInterval = 366 * 86_400

    /// Where choosing a time starts: the next whole hour but one, or eight in the morning when that is at night.
    static func start(now: Date, calendar: Calendar = .current) -> Date {
        let hour = (calendar.dateInterval(of: .hour, for: now)?.end ?? now).addingTimeInterval(3600)
        if (8...20).contains(calendar.component(.hour, from: hour)) { return hour }
        let morning = DateComponents(hour: 8, minute: 0, second: 0)
        return calendar.nextDate(after: now, matching: morning, matchingPolicy: .nextTime) ?? hour
    }
}

/// When a planned mail goes out, in words.
enum SendWords {
    /// "today at 18:00", "tomorrow at 08:00", "Mon at 08:00" within the next six days, else "3 Dec at 09:00".
    static func day(_ date: Date, now: Date, timeZone: TimeZone, twelveHour: Bool) -> String {
        let day = CalendarDay(date, in: timeZone)
        let time = ClockTime(date, in: timeZone).words(twelveHour: twelveHour)
        switch day.days(from: CalendarDay(now, in: timeZone)) {
        case 0: return "today at \(time)"
        case 1: return "tomorrow at \(time)"
        case 2...6: return "\(day.weekday) at \(time)"
        default: return "\(day.dayMonth) at \(time)"
        }
    }

    /// The same where the person is, in their own hours.
    static func day(_ date: Date, now: Date) -> String {
        day(date, now: now, timeZone: .current, twelveHour: EventWords.usesTwelveHours(.current))
    }
}
