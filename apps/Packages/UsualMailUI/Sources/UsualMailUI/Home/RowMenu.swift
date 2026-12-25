import SwiftUI
import UsualMailKit

/// A mail row's right-click menu (owner's request of 2026-11-18: "add a menu on right click, to put some quick actions
/// there"), on the rows of Home, Receipts, Notifications, To reply, Pinned, Snoozed and the Inbox page, and on Feed's
/// post headers, in groups: open, pick it, to do one thing to several, and everything its sender sent; read or unread;
/// archive; reply later, pin and snooze, in the mail page's words (`BarAction`), with the way back for a mail already
/// there; move to another category, a rule to do that always, and what its sender alerts for; "No reply needed" on a
/// mail whose answer is owed; then block the sender and move to the trash. Each choice is the person's own action, so
/// the undo strip says what happened. On a notification group's row the choices act on every thread in the group, and
/// read or unread follows the group (`unread`). On a row picked with others it is the menu of all of them
/// (`PickedMails`).
enum RowMenu {
    enum Item: Hashable {
        /// Opens the mail, as a click does.
        case open
        /// Picks the row, or lets it go (`ListPicks`).
        case select(picked: Bool)
        /// Everything its sender sent (`SenderPageView`).
        case sender(SenderLink)
        case act(String, ActionInput, destructive: Bool = false)
        /// One of several choices with the current one ticked; choosing the current one does nothing.
        case pick(String, ActionInput, current: Bool)
        case menu(String, [Item])
        /// Making a rule, or changing the one that sorted it (`RuleSheet`).
        case rule(RuleAsk)
        /// The sender's own choice of alerts, a menu of its own (`SenderAlertsMenu`).
        case alerts(SenderAlertsChoice)
        case divider

        var isDestructive: Bool {
            if case .act(_, _, true) = self { true } else { false }
        }
    }

    /// The categories a person can move a mail to, in the menu's order. Nobody can choose `unknown`, and a one-time
    /// code isn't offered.
    static let destinations: [UsualMailKit.Category] = [.conversation, .newsletter, .receipt, .invoice, .notification]

    /// The menu for `thread`; `unread` is whether the row reads as unread, the thread's own state unless given (a
    /// group's row: any of its threads). A thread that waits to come back at `now` can be unsnoozed, and snoozed again
    /// to change its time.
    /// On a server with Tasks (`tasks`), "Add to Tasks" or "Not a task" as the mail page's menu offers them, by the
    /// Tasks rows (`index`, `TaskRules.menuChoice`). `alerts`, on a server that raises them, is its sender's choice.
    /// `picked`, where rows can be picked, is whether this one is; `sender`, where senders have pages, whose it opens;
    /// `rules`, where rules are made, those it offers (`RuleAsk.offers`).
    static func items(
        for thread: MailThread, unread: Bool? = nil, now: Date, calendar: Calendar = .current, tasks: Bool = false,
        index: TaskRowIndex = TaskRowIndex(), alerts: SenderAlertsChoice? = nil, picked: Bool? = nil,
        sender: SenderLink? = nil, rules: [RuleAsk] = []
    ) -> [Item] {
        let read: Item = (unread ?? thread.unread) ? .act("Mark as read", .read) : .act("Mark as unread", .unread)
        // Reply later and pin as the mail page's buttons say them: "Remove from To reply" and "Unpin" for a mail
        // already there.
        let stacks = [BarAction.replyLater, .pin].compactMap { item($0.button(for: thread, now: now)) }
        let snooze = SnoozeChoice.choices(now: now, calendar: calendar).map {
            Item.act($0.title, $0.input)
        }
        var later: [Item] = stacks + [.menu("Snooze", snooze)]
        // A mail that waits to come back can also be unsnoozed, as the mail page's snooze button then does.
        let unsnooze = BarAction.snooze.button(for: thread, now: now)
        if unsnooze.chosen, let item = item(unsnooze) { later.append(item) }
        let moveTo = destinations.map {
            Item.pick(WhyWords.title($0), .categorize($0), current: thread.category == $0)
        }
        var last: [Item] = []
        // A thread of only the mailbox's own mail has no sender to block.
        if thread.sender != nil { last.append(.act("Block sender", .blockSender, destructive: true)) }
        last.append(.act("Move to Trash", .trash, destructive: true))
        // Archive, or for a mail already done (only search finds one), "Move to Inbox", as the mail page says it.
        let archive = BarAction.archive.button(for: thread, now: now)
        let choice = TaskRules.menuChoice(
            for: thread, index: index, today: CalendarDay(now, in: calendar.timeZone), tasks: tasks)
        let task: [Item] =
            choice.map { [$0 == .add ? .act("Add to Tasks", .task()) : .act("Not a task", .notTask)] } ?? []
        let owed: [Item] = thread.answerOwedBy == nil ? [] : [.act(OwedWords.settled, .noAnswer)]
        let groups: [[Item]] = [
            [.open] + (picked.map { [.select(picked: $0)] } ?? []) + (sender.map { [.sender($0)] } ?? []),
            [read],
            [.act(archive.title, archive.input ?? .done)],
            later,
            owed,
            task,
            [.menu("Move to", moveTo)] + rules.map(Item.rule) + (alerts.map { [.alerts($0)] } ?? []),
            last,
        ].filter { !$0.isEmpty }
        return Array(groups.joined(separator: [.divider]))
    }

    /// The threads a row menu's choice acts on: the row's own (`threads`: its thread, or a notification group's), and
    /// for "Not a task" on a mail in a Tasks row every thread of that row, as on the mail page and Home's rows
    /// (`TaskRules.together`; the final review of 2026-12-05: Search's, the Inbox page's and the Feed's menus took the
    /// task off the one mail, leaving the row).
    static func targets(of action: ActionInput, for thread: MailThread, threads: [String], index: TaskRowIndex)
        -> [String]
    {
        guard action == .notTask, let row = index.row(of: thread.id) else { return threads }
        return row.threadIDs
    }

    /// A mail page button as a menu item: its words and its action. None for a button that opens a menu instead.
    private static func item(_ button: BarButton) -> Item? {
        button.input.map { .act(button.title, $0) }
    }
}

/// The menu for a row, with the task's choice on a server with Tasks (`MailStore.hasTasks`). It does what is chosen
/// itself, as the person's own action, on the threads `RowMenu.targets` names, then runs `acted`.
private struct RowMenuContent: View {
    let thread: MailThread
    let unread: Bool?
    let now: Date
    let threads: [String]
    let open: () -> Void
    let acted: (() -> Void)?
    @Environment(MailStore.self) private var store
    @Environment(\.taskRows) private var taskRows
    @Environment(\.listPicks) private var picks
    @Environment(\.pickedRow) private var row
    @Environment(\.openSender) private var openSender
    @Environment(\.openRule) private var openRule

    var body: some View {
        if let picks, let row, picks.holds(row), picks.picked.count > 1 {
            Section(PicksBar.words(picks.picked.count, compact: false)) {
                RowMenuItems(
                    items: RowMenu.items(
                        for: PickedMails(picks.mails(in: store)), now: now, tasks: store.hasTasks, index: taskRows)
                ) { picks.act($0, in: store, index: taskRows) }
            }
        } else {
            RowMenuItems(
                items: RowMenu.items(
                    for: thread, unread: unread, now: now, tasks: store.hasTasks, index: taskRows,
                    alerts: SenderAlertsChoice(thread, in: store), picked: row.flatMap { picks?.holds($0) },
                    sender: openSender == nil ? nil : SenderLink(thread),
                    rules: openRule == nil ? [] : RuleAsk.offers(for: thread, in: store)),
                open: open, select: { if let row { picks?.toggle(row) } }, openSender: { openSender?($0) },
                openRule: { openRule?($0, saved: acted) }
            ) { action in
                let ids = RowMenu.targets(of: action, for: thread, threads: threads, index: taskRows)
                Task {
                    await store.perform(action, together: ids)
                    acted?()
                }
            }
        }
    }
}

/// The menu's items as a macOS menu: buttons, ticks for the current choice, submenus and separators.
struct RowMenuItems: View {
    let items: [RowMenu.Item]
    var open: () -> Void = {}
    var select: () -> Void = {}
    var openSender: (SenderLink) -> Void = { _ in }
    var openRule: (RuleAsk) -> Void = { _ in }
    let act: (ActionInput) -> Void

    var body: some View {
        ForEach(Array(items.enumerated()), id: \.offset) { _, item in
            switch item {
            case .open:
                Button("Open", action: open)
            case .select(let picked):
                Button(picked ? "Deselect" : "Select", action: select)
            case .sender(let sender):
                Button(sender.title) { openSender(sender) }
            case .act(let title, let input, let destructive):
                Button(title, role: destructive ? .destructive : nil) { act(input) }
            case .pick(let title, let input, let current):
                Toggle(title, isOn: Binding(get: { current }, set: { _ in if !current { act(input) } }))
            case .menu(let title, let inner):
                Menu(title) { RowMenuItems(items: inner, act: act) }
            case .rule(let ask):
                Button(ask.title) { openRule(ask) }
            case .alerts(let choice):
                SenderAlertsMenu(choice: choice)
            case .divider:
                Divider()
            }
        }
    }
}

extension View {
    /// The row's right-click menu for `thread`, read or unread as `unread` says when given. Right-clicking only shows
    /// it; choosing an item acts, as the person's own action, on the threads the row stands for (`threads`: the thread
    /// alone unless given, as a notification group's row gives its group's), "Not a task" on its Tasks row
    /// (`RowMenu.targets`), then runs `acted` (search asks its results again). The snooze times, and whether the
    /// thread still waits to come back, are worked out for `now` (the store's, where the row has it) when the menu is
    /// drawn.
    func rowMenu(
        for thread: MailThread, unread: Bool? = nil, now: Date = Date(), threads: [String]? = nil,
        open: @escaping () -> Void, acted: (() -> Void)? = nil
    ) -> some View {
        rowContextMenu {
            RowMenuContent(
                thread: thread, unread: unread, now: now, threads: threads ?? [thread.id], open: open, acted: acted)
        }
    }
}
