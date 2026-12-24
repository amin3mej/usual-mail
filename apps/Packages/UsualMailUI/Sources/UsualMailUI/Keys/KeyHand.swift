import SwiftUI
import UsualMailKit

/// Does what the keys ask in the mail window, on the open mail or the chosen row, as the bar's buttons and the row's menu
/// would.
@MainActor
struct KeyHand {
    let nav: Binding<Navigation>
    let store: MailStore
    let cursor: ListCursor
    let desk: KeyDesk
    var taskRows = TaskRowIndex()
    var letters = true
    var compose: ComposeAction? = nil
    /// Does something to the open mail, from the list it came from (`MailWindow.act`).
    let act: (ActionInput, String) -> Void
    /// Search, its field ready.
    let openSearch: () -> Void
    /// Says there is nothing to take back.
    var beep: () -> Void = {}

    /// Takes a key pressed in the window; `scroll` moves what is on the card, false when it can't go further, and with
    /// nil holds it still where a key was moving it. False for a key that asks for nothing here, which goes on as if
    /// nobody had heard it: the Mac beeps.
    func hear(_ press: PressedKey, scroll: (KeyScroll?) -> Bool) -> Bool {
        if desk.panel != nil {
            switch desk.answer(press) {
            case .nothing: break
            case .close: desk.panel = nil
            case .choose(let choice): snooze(choice)
            }
            return true
        }
        let going = desk.takeGoing()
        guard let key = MailKey(press, letters: letters, going: going) else { return false }
        // Held down, a key does its work once, unless it moves.
        if press.repeats, !key.goesOn { return true }
        if key == .go {
            desk.startGoing()
            return true
        }
        guard let step = KeyStep(key, at: place) else { return false }
        return take(step, scroll: scroll)
    }

    /// What a key finds in the window now.
    var place: KeyPlace {
        let nav = nav.wrappedValue
        let listed = cursor.list?.place == nav.place && !cursor.rows.isEmpty
        let row = nav.reading == nil && listed ? cursor.target : nil
        let mail = nav.reading.map(store.openMail) ?? row?.mail.flatMap { store.lists.thread(id: $0) }
        let owed = nav.place == .toReply && nav.reading == nil && mail?.stack != .replyLater
        return KeyPlace(
            reading: nav.reading != nil,
            searching: nav.place == .search && nav.reading == nil,
            hasRows: listed,
            hasRow: row != nil,
            mail: mail,
            unread: row.map { $0.threads.contains { store.lists.thread(id: $0)?.unread == true } } ?? mail?.unread
                ?? false,
            owedBy: owed ? mail?.answerOwedBy : nil,
            answers: store.answers(to: mail),
            task: mail.flatMap {
                TaskRules.menuChoice(
                    for: $0, index: taskRows, today: CalendarDay(store.now, in: .current), tasks: store.hasTasks)
            },
            tasks: store.hasTasks,
            writes: compose != nil,
            profile: nav.activeProfile,
            now: store.now)
    }

    /// What the menus do here: write from the profile showing, answer the open mail or the chosen row, and show the keys.
    var commands: MailCommands {
        var commands = MailCommands(showKeys: { desk.panel = .keys })
        guard let compose else { return commands }
        let nav = nav.wrappedValue
        commands.write = { [profile = nav.activeProfile] in compose(.new(inboxId: profile)) }
        // Read by the window's body, so the menus follow the choice.
        guard nav.reading != nil || cursor.chosen != nil else { return commands }
        let here = place
        // Whether a chosen row's mail reaches more people than its sender isn't known until it is opened.
        commands.answers =
            here.reading ? here.answers : Answer.allCases.filter { KeyStep(.answer($0), at: here) != nil }
        commands.answer = { answer in
            if let step = KeyStep(.answer(answer), at: place) { _ = take(step) }
        }
        return commands
    }

    func take(_ step: KeyStep, scroll: (KeyScroll?) -> Bool = { _ in false }) -> Bool {
        if case .scroll(let how) = step {
            guard scroll(how) else { return false }
            // The list went on without the chosen row.
            if nav.wrappedValue.reading == nil { cursor.scrolledByHand() }
            return true
        }
        // Whatever else they ask is about what they see now.
        _ = scroll(nil)
        switch step {
        case .move(let by): return move(by)
        case .open:
            guard let row = cursor.target else { return false }
            open(row)
        case .back: withAnimation(Motion.move) { nav.wrappedValue.back() }
        case .hide: return cursor.hide()
        case .scroll: break
        case .act(let action):
            guard let target else { return false }
            act(action, on: target)
        case .snooze:
            guard let target, let mail = place.mail else { return false }
            desk.panel = .snooze(.init(mail, on: target, now: store.now))
        case .compose(let target):
            guard let compose else { return false }
            compose(target)
        case .undo: undo()
        case .search: openSearch()
        case .help: desk.panel = .keys
        case .go(let place): go(to: place)
        }
        return true
    }

    /// The open mail, else the chosen row.
    private var target: KeyDesk.Target? {
        nav.wrappedValue.reading.map { .open($0) } ?? cursor.target.map { .row($0) }
    }

    /// From row to row, or from the open mail to the next one of its list.
    private func move(_ step: Int) -> Bool {
        let nav = nav.wrappedValue
        guard cursor.list?.place == nav.place else { return false }
        guard let reading = nav.reading else { return cursor.move(step) }
        guard let row = cursor.walk(step, from: reading) else { return false }
        open(row)
        return true
    }

    /// As a click on the row: a group's opens its newest mail and marks the others read.
    private func open(_ row: ListCursor.Row) {
        switch row.opens {
        case .draft(let id):
            if let draft = store.lists.drafts(inbox: nil).first(where: { $0.id == id }) {
                compose?(store.composeTarget(for: draft))
            }
        case .mail(let id):
            let threads = row.threads.compactMap { store.lists.thread(id: $0) }
            let unread = threads.count > 1 ? threads.filter { $0.unread && !$0.screened }.map(\.id) : []
            if !unread.isEmpty { Task { await store.markRead(opening: unread) } }
            withAnimation(Motion.move) { nav.wrappedValue.open(id) }
        }
    }

    private func act(_ action: ActionInput, on target: KeyDesk.Target) {
        switch target {
        case .open(let id): act(action, id)
        case .row(let row):
            guard let id = row.mail, let mail = store.lists.thread(id: id) else { return }
            cursor.acted(on: row)
            // In Screening it is about the sender, whom one mail names.
            let ids = RowMenu.targets(
                of: action, for: mail, threads: mail.screened ? [id] : row.threads, index: taskRows)
            Task { await store.perform(action, together: ids) }
        }
    }

    /// The time chosen in the panel, with a key or a click.
    func snooze(_ choice: KeyDesk.Snoozing.Choice) {
        guard case .snooze(let snoozing) = desk.panel else { return }
        desk.panel = nil
        act(choice.input, on: snoozing.target)
    }

    /// The strip says what was taken back; its row is chosen where the list has it.
    private func undo() {
        Task {
            switch await store.undoNewest() {
            case .action:
                if let step = store.undoneStep, step.outcome == .undone { cursor.returned(step.threadIDs) }
            case .mail(let draft): compose?(store.composeTarget(for: draft))
            case .nothing: beep()
            }
        }
    }

    /// As the tabs and the rail go there, each stack as it was left; where the window is already, back to its list.
    private func go(to place: Place) {
        withAnimation(Motion.move) {
            let here = nav.wrappedValue.place == place
            nav.wrappedValue.show(place)
            if here, nav.wrappedValue.reading != nil { nav.wrappedValue.back() }
        }
    }
}
