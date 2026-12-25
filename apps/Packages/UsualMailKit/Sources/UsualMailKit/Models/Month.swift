import Foundation

/// A month of a year, in the calendar the app writes its dates in.
public struct Month: Hashable, Comparable, Sendable {
    public let year: Int
    /// 1 to 12.
    public let month: Int

    public init(year: Int, month: Int) {
        self.year = year
        self.month = month
    }

    /// The month `moment` falls in for someone in `timeZone`.
    public init(_ moment: Date, in timeZone: TimeZone = .current) {
        let parts = Self.calendar(in: timeZone).dateComponents([.year, .month], from: moment)
        self.init(year: parts.year ?? 1970, month: parts.month ?? 1)
    }

    /// "2026-11"; nil for anything else.
    public init?(_ text: String) {
        let parts = text.split(separator: "-", omittingEmptySubsequences: false)
        guard parts.count == 2, parts[0].count == 4, parts[1].count == 2, let year = Int(parts[0]),
            let month = Int(parts[1]), (1...12).contains(month)
        else { return nil }
        self.init(year: year, month: month)
    }

    /// The month whose books are done at `now`: the last one until the middle of a month, then the month itself.
    public static func ofBooks(at now: Date, in timeZone: TimeZone = .current) -> Month {
        let day = calendar(in: timeZone).component(.day, from: now)
        let month = Month(now, in: timeZone)
        return day <= 15 ? month.back(1) : month
    }

    /// So many months before it.
    public func back(_ months: Int) -> Month {
        let count = year * 12 + month - 1 - months
        return Month(year: count / 12, month: count % 12 + 1)
    }

    /// From its first moment on and before the next month's, for someone in `timeZone`.
    public func time(in timeZone: TimeZone = .current) -> Range<Date> {
        start(in: timeZone)..<back(-1).start(in: timeZone)
    }

    /// "November 2026".
    public var name: String { "\(Self.names[month - 1]) \(String(year))" }

    public static func < (lhs: Month, rhs: Month) -> Bool {
        (lhs.year, lhs.month) < (rhs.year, rhs.month)
    }

    private func start(in timeZone: TimeZone) -> Date {
        Self.calendar(in: timeZone).date(from: DateComponents(year: year, month: month, day: 1)) ?? .distantPast
    }

    private static func calendar(in timeZone: TimeZone) -> Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        return calendar
    }

    private static let names = [
        "January", "February", "March", "April", "May", "June", "July", "August", "September", "October", "November",
        "December",
    ]
}
