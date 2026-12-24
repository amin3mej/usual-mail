import Foundation
import UsualMailKit

/// What a sender's page says.
enum SenderWords {
    static let none = "No mail from them here."
    static let blocked = "Blocked: what they send arrives archived."
    static let new = "Not let in yet: what they send waits in Screening."
    /// Under their mail, once all of it is listed.
    static let foot = "This is what your server has. Older mail may still be in the mailbox."

    /// How much they sent: "128 mails since 12 Mar 2024 · 12 not archived · 3 unread".
    static func count(_ mail: SenderMail, now: Date, timeZone: TimeZone = .current) -> String {
        guard mail.threads > 0 else { return none }
        let isOne = mail.threads == 1
        var total = isOne ? "1 mail" : "\(mail.threads) mails"
        // A conversation is one mail here, as in every list, however often they wrote in it.
        if mail.messages > mail.threads { total += " with \(mail.messages) messages" }
        if let first = mail.firstAt, mail.messages > 1 || !isOne {
            let day = CalendarDay(first, in: timeZone)
            let today = CalendarDay(now, in: timeZone)
            if day < today { total += " since \(day.dayMonth)" + (day.year == today.year ? "" : " \(day.year)") }
        }
        let left: String? =
            if mail.open == 0 {
                isOne ? "archived" : "all archived"
            } else {
                isOne ? nil : "\(mail.open) not archived"
            }
        let unread: String? = mail.unread == 0 ? nil : isOne ? "unread" : "\(mail.unread) unread"
        return [total, left, unread].compactMap(\.self).joined(separator: " · ")
    }

    /// The button their alerts are chosen from.
    static func alerts(_ chosen: SenderAlerts?) -> String {
        switch chosen {
        case .always?: "Alerts: always"
        case .never?: "Alerts: never"
        case nil, .unknown?: "Alerts"
        }
    }

    /// How the sender stands, where that isn't as usual.
    static func standing(_ standing: SenderStanding) -> String? {
        switch standing {
        case .blocked: blocked
        case .new: new
        case .letIn, .unknown: nil
        }
    }

    /// How asking them to stop went. What the server says of a request that failed counts on the block that went with
    /// it ("They stay blocked, …"), so nothing of it once they are let in again.
    static func asked(_ mail: SenderMail) -> String? {
        guard let asked = mail.unsubscribe else { return nil }
        let failed = asked.state == .failed || (asked.state == .needsPerson && asked.page == nil)
        return failed && mail.standing != .blocked ? nil : BlockedWords.unsubscribe(asked)
    }
}

/// Something their page offers to do: to all of their mail, or about them.
enum SenderOffer: Hashable, CaseIterable {
    case letIn, archive, read, trash, block, unsubscribe

    /// What there is to do, the sender first while nobody has decided about them. `sendsLists`: some of their mail is a
    /// newsletter or a notification, so there is something to be taken off.
    static func all(for mail: SenderMail, sendsLists: Bool) -> [SenderOffer] {
        let decided = mail.standing != .new
        let asked = mail.unsubscribe.map { $0.state != .failed } ?? false
        let order: [(SenderOffer, Bool)] = [
            (.letIn, mail.standing == .new || mail.standing == .blocked),
            (.block, !decided),
            (.archive, mail.open > 0),
            (.read, mail.unread > 0),
            (.trash, mail.threads > 0),
            (.block, decided && mail.standing != .blocked),
            (.unsubscribe, sendsLists && !asked && mail.threads > 0),
        ]
        return order.filter(\.1).map(\.0)
    }

    func title(for mail: SenderMail) -> String {
        switch self {
        case .letIn: mail.standing == .blocked ? "Unblock" : "Let in"
        case .archive: mail.open == 1 ? "Archive 1 mail" : "Archive all \(mail.open)"
        case .read: mail.unread == 1 ? "Mark 1 as read" : "Mark all as read"
        case .trash: mail.threads == 1 ? "Move to Trash" : "Move all \(mail.threads) to Trash"
        case .block: "Block"
        case .unsubscribe: "Unsubscribe"
        }
    }

    var icon: Icon {
        switch self {
        case .letIn: .letIn
        case .archive: .archive
        case .read: .markRead
        case .trash: .remove
        case .block: .block
        case .unsubscribe: .blocked
        }
    }

    /// What is asked before it: throwing away everything somebody sent, and what Undo can't wholly take back.
    func question(for mail: SenderMail, name: String) -> SenderQuestion? {
        switch self {
        case .trash:
            let name = ActionWords.cut(HomeWords.oneLine(name), at: 40)
            let all = mail.threads > 1
            return SenderQuestion(
                title: all
                    ? "Move all \(mail.threads) mails from \(name) to Trash?"
                    : "Move the mail from \(name) to Trash?",
                words: (all && mail.open < mail.threads ? "The archived ones too. " : "")
                    + "Undo brings \(all ? "them" : "it") back; later, look in your mailbox's trash.",
                button: "Move to Trash")
        case .unsubscribe:
            let asks = SwipeQuestion.unsubscribe
            return SenderQuestion(title: asks.title(name), words: asks.words, button: asks.button)
        case .letIn, .archive, .read, .block:
            return nil
        }
    }
}

/// What the page asks in the system's dialog before it does something.
struct SenderQuestion: Equatable {
    let title: String
    let words: String
    let button: String
}

/// A mail's words on its sender's page: its own, as every list has them, without who it is from; before them, where it
/// is once it isn't waiting in a list to be seen to.
struct SenderRowWords: RowWords {
    let title: String
    let subtitle: String

    init(_ thread: MailThread, inbox: Inbox?, now: Date, timeZone: TimeZone = .current, locale: Locale = .current) {
        let own = RailList.words(
            for: thread, inbox: inbox, today: CalendarDay(now, in: timeZone),
            twelveHour: EventWords.usesTwelveHours(locale), timeZone: timeZone, locale: locale)
        let subject = HomeWords.oneLine(thread.subject)
        title = own?.title ?? (subject.isEmpty ? "(no subject)" : subject)
        let summary = HomeWords.oneLine(thread.summary ?? "")
        let about = own?.subtitle ?? (summary.isEmpty ? HomeWords.oneLine(thread.snippet) : summary)
        subtitle = [Self.place(of: thread, now: now), about.isEmpty ? nil : about].compactMap(\.self)
            .joined(separator: " · ")
    }

    private static func place(of thread: MailThread, now: Date) -> String? {
        thread.done || thread.isWaiting(at: now) || thread.stack != nil
            ? SearchWords.place(of: thread, now: now) : nil
    }
}
