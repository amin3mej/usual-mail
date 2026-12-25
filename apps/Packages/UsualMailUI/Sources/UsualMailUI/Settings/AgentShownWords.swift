import Foundation
import UsualMailKit

/// What Settings says about the person's agents, beside core's own words for what one may do and did.
extension AgentWords {
    static let title = "Agents"
    static let none =
        "None yet. Claude, ChatGPT or another assistant can look things up in your mail for you, and leave you drafts, in "
        + "the inboxes you choose."
    static let always =
        "Whatever you let them do, they never see mail your server recognises as a one-time code, a sign-in link or a "
        + "password reset, and they can't send mail."

    // MARK: One agent

    static let may = "What it may do"
    static let did = "What it read and did"
    static let nothing = "Nothing"
    static let nothingYet = "Nothing yet."
    static let noInbox = "It sees no inbox."
    static let acrossInboxes = "Across its inboxes"
    static let closed = "Closed to agents. A choice here opens it for this one only."
    static let limits =
        "Whatever you choose, it never sees mail your server recognises as a one-time code, a sign-in link or a password "
        + "reset, and it can't send mail, approve its own proposals or change settings."
    static let kept =
        "Newest first, kept for \(AgentLogEntry.days) days. The same thing done again in the same hour is one line."

    /// "Read: Northwind Studio · Read and draft: Harbor & Pine": what an agent may do, by what it may do, least first.
    static func summary(_ levels: [String: AgentLevel], in inboxes: [Inbox]) -> String {
        let given = inboxes.compactMap { inbox in levels[inbox.id].map { (inbox.name, $0) } }
        guard let first = given.first?.1 else { return noInbox }
        if given.count > 1, given.count == inboxes.count, given.allSatisfy({ $0.1 == first }) {
            return "\(name(first)): every inbox"
        }
        let order =
            AgentLevel.known + Set(given.map(\.1)).subtracting(AgentLevel.known).sorted { $0.rawValue < $1.rawValue }
        return order.compactMap { level in
            let names = given.filter { $0.1 == level }.map(\.0)
            return names.isEmpty ? nil : "\(name(level)): \(few(names))"
        }.joined(separator: " · ")
    }

    /// Three names at most, and how many more.
    private static func few(_ names: [String]) -> String {
        guard names.count > 4 else { return names.joined(separator: ", ") }
        return "\(names.prefix(3).joined(separator: ", ")) and \(names.count - 3) more"
    }

    /// How an agent came here and when it was last seen: "Signed in from claude.ai · connected 13 Nov · last seen 6m
    /// ago".
    static func facts(_ agent: Device, now: Date, calendar: Calendar = .current) -> String {
        let since = day(agent.createdAt, now: now, timeZone: calendar.timeZone)
        let came = agent.signedInFrom.map { ["Signed in from \($0)", "connected \(since)"] } ?? ["Paired \(since)"]
        let seen = agent.lastSeenAt.map { "last seen \(ago($0, now: now, calendar: calendar))" } ?? "not seen yet"
        return (came + [seen]).joined(separator: " · ")
    }

    /// Where it did something, and when: "Northwind Studio · today at 09:12". An inbox that is gone goes unnamed.
    static func place(
        _ entry: AgentLogEntry, in inboxes: [Inbox], now: Date, timeZone: TimeZone = .current,
        twelveHour: Bool = EventWords.usesTwelveHours(.current)
    ) -> String {
        let place = entry.inboxId.map { id in inboxes.first { $0.id == id }?.name } ?? acrossInboxes
        let time = ClockTime(entry.at, in: timeZone).words(twelveHour: twelveHour)
        return [place, "\(day(entry.at, now: now, timeZone: timeZone)) at \(time)"].compactMap(\.self)
            .joined(separator: " · ")
    }

    /// "today", "yesterday", else "13 Nov", with the year when it isn't this one.
    private static func day(_ date: Date, now: Date, timeZone: TimeZone) -> String {
        let (day, today) = (CalendarDay(date, in: timeZone), CalendarDay(now, in: timeZone))
        switch today.days(from: day) {
        case 0: return "today"
        case 1: return "yesterday"
        default: return day.year == today.year ? day.dayMonth : "\(day.dayMonth) \(day.year)"
        }
    }

    /// "just now", "6m ago", "yesterday", "Mon", "13 Nov".
    private static func ago(_ date: Date, now: Date, calendar: Calendar) -> String {
        switch HomeWords.ago(date, now: now, calendar: calendar) {
        case "now": "just now"
        case "Yesterday": "yesterday"
        case let words: words
        }
    }

    static func remove(_ agent: Device) -> Question {
        let again =
            agent.signedInFrom == nil
            ? "To use it again, pair it with a new code." : "To use it again, connect it again from the assistant."
        return Question(
            title: "Remove \(agent.name)?", words: "It is locked out at once. \(again)", button: "Remove")
    }
}
