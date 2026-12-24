import Foundation
import UsualMailKit

/// The mails the person picked, and what can be done to all of them at once (`ListPicks`).
struct PickedMails: Equatable {
    let mails: [MailThread]

    init(_ mails: [MailThread]) {
        self.mails = mails
    }

    /// Whether every one of them waits in Screening, where a choice is about who sent it.
    var isScreened: Bool { !mails.isEmpty && mails.allSatisfy(\.screened) }

    /// The bar's buttons for them.
    var actions: [BarAction] {
        isScreened ? [.letIn, .block, .trash] : [.read, .trash, .archive, .more]
    }

    /// The button for all of them at `now`: the way back ("Unpin", "Move to Inbox") only when it is every one's.
    func button(for action: BarAction, now: Date) -> BarButton {
        let buttons = mails.map { action.button(for: $0, now: now) }
        guard let first = buttons.first, buttons.allSatisfy({ $0 == first }) else {
            return BarButton(title: action.title, input: action.input, chosen: false)
        }
        return first
    }

    /// The mails `action` is done to: for one about senders, one of each sender's, as it is the sender's whole mail
    /// that comes in or goes; for "Not a task", every mail of the Tasks rows they are in; else those it changes, so
    /// what is archived already isn't counted among what was archived now.
    func targets(of action: ActionInput, index: TaskRowIndex) -> [String] {
        switch action {
        case .allowSender, .blockSender:
            var senders: Set<SenderKey> = []
            return mails.filter { $0.senderKey.map { senders.insert($0).inserted } ?? false }.map(\.id)
        case .notTask:
            var seen: Set<String> = []
            return mails.flatMap { index.row(of: $0.id)?.threadIDs ?? [$0.id] }.filter { seen.insert($0).inserted }
        default:
            let changed = mails.filter { $0.placement.applying(action) != $0.placement }
            return (changed.isEmpty ? mails : changed).map(\.id)
        }
    }

    /// What Tasks offers for all of them alike (`TaskRules.menuChoice`).
    func task(index: TaskRowIndex, today: CalendarDay, tasks: Bool) -> TaskRules.Choice? {
        let choices = Set(mails.map { TaskRules.menuChoice(for: $0, index: index, today: today, tasks: tasks) })
        return choices.count == 1 ? choices.first ?? nil : nil
    }

    /// How many people sent them.
    var senders: Int { Set(mails.compactMap(\.senderKey)).count }
}

extension RowMenu {
    /// The menu for several mails: what the menu of one offers and can be done to all of them. `beside`: beside the
    /// bar's own buttons, which it then leaves out.
    static func items(
        for picked: PickedMails, beside bar: Bool = false, now: Date, calendar: Calendar = .current,
        tasks: Bool = false,
        index: TaskRowIndex = TaskRowIndex()
    ) -> [Item] {
        func item(_ action: BarAction) -> Item? {
            let button = picked.button(for: action, now: now)
            return button.input.map { .act(button.title, $0) }
        }
        let trash = Item.act("Move to Trash", .trash, destructive: true)
        if picked.isScreened {
            return [
                .act("Let in", .allowSender), .act("Block", .blockSender, destructive: true), .divider, trash,
            ]
        }
        let snooze = SnoozeChoice.choices(now: now, calendar: calendar).map { Item.act($0.title, $0.input) }
        // There only when all of them wait to come back: snoozing asks until when.
        let unsnooze = item(.snooze)
        let owed = picked.mails.allSatisfy { $0.answerOwedBy != nil }
        let task: Item? =
            switch picked.task(index: index, today: CalendarDay(now, in: calendar.timeZone), tasks: tasks) {
            case .add: .act("Add to Tasks", .task())
            case .notTask: .act("Not a task", .notTask)
            case nil: nil
            }
        let moveTo = destinations.map { place in
            Item.pick(
                WhyWords.title(place), .categorize(place), current: picked.mails.allSatisfy { $0.category == place })
        }
        let block: Item? =
            picked.senders == 0
            ? nil : .act(picked.senders == 1 ? "Block sender" : "Block senders", .blockSender, destructive: true)
        let groups: [[Item?]] = [
            bar ? [] : [item(.read)],
            bar ? [] : [item(.archive)],
            [item(.replyLater), item(.pin), .menu("Snooze", snooze), unsnooze],
            [owed ? .act(OwedWords.settled, .noAnswer) : nil],
            [task],
            [.menu("Move to", moveTo)],
            [block, bar ? nil : trash],
        ]
        return Array(groups.map { $0.compactMap(\.self) }.filter { !$0.isEmpty }.joined(separator: [.divider]))
    }
}
