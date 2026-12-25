import Foundation
import UsualMailKit

/// The words on alerts in Settings and in a mail's menus.
enum AlertWords {
    /// What an inbox raises alerts for, in a line: "People and codes · weekdays, 08:00 to 18:00".
    static func summary(_ alerts: InboxAlerts, twelveHour: Bool) -> String {
        var kinds: [String] = []
        if alerts.people { kinds.append("people") }
        if alerts.codes { kinds.append("codes") }
        if alerts.newSenders { kinds.append("new senders") }
        guard let last = kinds.popLast() else { return "Only senders you choose" }
        let list = kinds.isEmpty ? "Only \(last)" : "\(kinds.joined(separator: ", ")) and \(last)"
        let words = list.prefix(1).uppercased() + list.dropFirst()
        guard let hours = alerts.hours, alerts.people || alerts.newSenders else { return words }
        return "\(words) · \(Self.hours(hours, twelveHour: twelveHour))"
    }

    /// "weekdays, 08:00 to 18:00"; the days alone when they are whole.
    static func hours(_ hours: AlertHours, twelveHour: Bool) -> String {
        let days = days(hours.days)
        guard let from = ClockTime(hours.from), let to = ClockTime(hours.to),
            hours.from != "00:00" || hours.to != "00:00"
        else { return days }
        return "\(days), \(from.words(twelveHour: twelveHour)) to \(to.words(twelveHour: twelveHour))"
    }

    /// "every day", "weekdays", "weekends", "Mon to Thu", "Mon, Wed and Fri".
    static func days(_ days: [Int]) -> String {
        let days = Set(days).filter { (1...7).contains($0) }.sorted()
        switch days {
        case [1, 2, 3, 4, 5, 6, 7]: return "every day"
        case [1, 2, 3, 4, 5]: return "weekdays"
        case [6, 7]: return "weekends"
        default: break
        }
        let names = days.map { String(day($0).prefix(3)) }
        guard let first = names.first, let last = names.last, names.count > 1 else { return names.first ?? "never" }
        if names.count > 2, days[days.count - 1] - days[0] == days.count - 1 { return "\(first) to \(last)" }
        return "\(names.dropLast().joined(separator: ", ")) and \(last)"
    }

    /// 1 is Monday.
    static func day(_ day: Int) -> String {
        ["Monday", "Tuesday", "Wednesday", "Thursday", "Friday", "Saturday", "Sunday"][day - 1]
    }

    /// Where the times are kept, when that isn't where the person is: "Europe/Berlin" as "Berlin".
    static func elsewhere(_ timeZone: String, here: TimeZone = .current, at now: Date = Date()) -> String? {
        guard timeZone != here.identifier else { return nil }
        // Two names for the same clock tell the person nothing.
        if let there = TimeZone(identifier: timeZone), there.secondsFromGMT(for: now) == here.secondsFromGMT(for: now) {
            return nil
        }
        return (timeZone.split(separator: "/").last ?? "").replacingOccurrences(of: "_", with: " ")
    }

    // MARK: This device

    static let onThisDevice = "Show alerts on \(SettingsWords.device)"

    static let what =
        "For mail a person wrote and for sign-in codes, unless you choose otherwise below. Newsletters, receipts and "
        + "updates stay quiet."

    #if os(macOS)
        static let refused = "Notifications for Usual Mail are off in System Settings."
        static let openSettings = "Open System Settings…"
        static let whileOpen = "Alerts come while Usual Mail is open, also with its window closed."
        static let atLogin = "Open Usual Mail when you log in"
        static let approveLogin = "macOS asks you to allow this in System Settings, under Login Items."
    #else
        static let refused = "Notifications for Usual Mail are off in your iPhone's Settings."
        static let openSettings = "Open Settings…"
        /// The way `docs/contract-alerts.md` ("Reaching an iPhone") describes.
        static let through =
            "They come through Usual Labs and Apple, sealed so that only this iPhone can read them."
    #endif

    /// An iPhone build that names no relay.
    static let noRelay =
        "This version can't show alerts on an iPhone yet. What you choose here applies to Usual Mail on your Mac."

    static func tested(_ test: PushTest) -> String {
        test.result == .sent ? "Sent. It should be here in a few seconds." : test.detail ?? "It didn't go out."
    }

    // MARK: Senders

    static let noSenders = "None yet."
    static let senders =
        "In the menu of any mail you can set its sender to always alert, also outside an inbox's times, or never."
}

/// A sender's own choice of alerts, as a mail's menus offer it: as their inbox is set, always or never.
struct SenderAlertsChoice: Hashable {
    let sender: Address
    let inboxId: String
    /// Nil: as the inbox is set.
    let chosen: SenderAlerts?

    static let options: [SenderAlerts?] = [nil, .always, .never]

    init(sender: Address, inboxId: String, chosen: SenderAlerts?) {
        self.sender = sender
        self.inboxId = inboxId
        self.chosen = chosen
    }

    /// Nil for a thread of only the mailbox's own mail, for a sender not let in yet, who is asked about first, and until
    /// the server has said what was chosen.
    @MainActor
    init?(_ thread: MailThread, in store: MailStore) {
        guard store.raisesAlerts, store.alertSenders != nil, !thread.screened, let email = thread.sender,
            let inbox = store.lists.inbox(id: thread.inboxId)
        else { return nil }
        self.init(
            sender: thread.participants.first { $0.email.lowercased() == email } ?? Address(email: email),
            inboxId: inbox.id, chosen: store.alerts(from: email, in: inbox.id))
    }

    var title: String { "Alerts from \(sender.displayName)" }

    static func title(of option: SenderAlerts?) -> String {
        switch option {
        case nil: "Same as the inbox"
        case .always?: "Always"
        case .never?: "Never"
        case .unknown(let raw)?: raw
        }
    }
}
