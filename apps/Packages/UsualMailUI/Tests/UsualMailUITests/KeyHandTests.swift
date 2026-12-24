import SwiftUI
import Testing
import UsualMailKit

@testable import UsualMailUI

/// The keys at work in a window (`KeyHand`), on the sample: what each does to the chosen row, to the open mail and to
/// the panel over them.
@MainActor
struct KeyHandTests {
    /// A window without its views: where it is, its list's cursor, and what the keys asked of it.
    @MainActor
    private final class Window {
        var nav: Navigation {
            didSet {
                guard nav != oldValue else { return }
                desk.panel = nil
                if let id = nav.reading, id != oldValue.reading { cursor.opened(id) }
            }
        }
        let store: MailStore
        let cursor = ListCursor()
        let desk = KeyDesk()
        var letters = true
        var writes = true
        /// The page can still be scrolled.
        var hasMore = true
        /// What moved the page, and nil for each time it was held still.
        private(set) var scrolls: [KeyScroll?] = []
        var scrolled: [KeyScroll] { scrolls.compactMap { $0 } }
        private(set) var done: [(action: ActionInput, on: String)] = []
        private(set) var composed: [ComposeTarget] = []
        private(set) var searches = 0
        private(set) var beeps = 0

        init(_ place: Place = .tab(.home), rows: [ListCursor.Row], store: MailStore) {
            nav = Navigation(place: place)
            self.store = store
            show(rows)
            cursor.sees(rows.map(\.id))
        }

        /// The list of the place showing.
        func show(_ rows: [ListCursor.Row]) {
            cursor.show(rows, in: .init(place: nav.place, inbox: nil))
        }

        var hand: KeyHand {
            KeyHand(
                nav: Binding(get: { self.nav }, set: { self.nav = $0 }), store: store, cursor: cursor, desk: desk,
                letters: letters, compose: writes ? ComposeAction { self.composed.append($0) } : nil,
                act: { self.done.append(($0, $1)) }, openSearch: { self.searches += 1 }, beep: { self.beeps += 1 })
        }

        /// Whether each key was taken.
        @discardableResult
        func press(_ keys: PressedKey...) -> [Bool] {
            keys.map { key in
                hand.hear(key) {
                    scrolls.append($0)
                    return hasMore
                }
            }
        }

        /// Whether every letter was taken.
        @discardableResult
        func type(_ letters: String) -> Bool {
            letters.allSatisfy { press(PressedKey(key: .types($0)))[0] }
        }
    }

    private func rows(_ ids: String...) -> [ListCursor.Row] {
        ids.map { .init($0, id: .row($0)) }
    }

    private func window(
        _ place: Place = .tab(.home), rows: [ListCursor.Row]? = nil, data: SampleData = .bundled
    ) async throws -> Window {
        Window(
            place, rows: rows ?? self.rows("thr_1", "thr_2", "thr_14"),
            store: try await MailStore.sample(data, keepsActions: true))
    }

    private func thread(_ id: String, in window: Window) throws -> MailThread {
        try #require(window.store.lists.thread(id: id))
    }

    /// The mails the person's last action was on, once the server has done it.
    private func touched(_ window: Window) -> [String] {
        window.store.lastAction?.records.map(\.threadId) ?? []
    }

    /// An archived mail is in none of the lists.
    private func isArchived(_ id: String, in window: Window) -> Bool {
        window.store.lists.thread(id: id)?.done ?? true
    }

    // MARK: Sorting

    @Test func eArchivesTheChosenRowAndGoesOnToTheNext() async throws {
        let window = try await window()
        #expect(!window.type("e"), "nothing is chosen")
        #expect(window.type("jj"))
        #expect(window.cursor.chosen == .row("thr_2"))
        #expect(window.type("e"))
        try await waitUntil("it is archived") { self.isArchived("thr_2", in: window) }
        #expect(window.done.isEmpty, "a row's is the store's, not the open mail's")
        window.show(rows("thr_1", "thr_14"))
        #expect(window.cursor.chosen == .row("thr_14"))
        #expect(!isArchived("thr_14", in: window) && !isArchived("thr_1", in: window))
    }

    @Test func onAnOpenMailTheWindowDoesItAsItsButtonsDo() async throws {
        let window = try await window()
        window.nav.open("thr_1")
        #expect(window.type("e"))
        #expect(window.done.map(\.action) == [.done] && window.done.map(\.on) == ["thr_1"])
        #expect(window.store.lastAction == nil)
        // The open mail's, whatever row is chosen in the list under it.
        #expect(window.type("s"))
        #expect(window.done.last?.on == "thr_1")
        #expect(window.press(PressedKey(key: .types("#"))) == [true])
        #expect(window.done.last?.action == .trash)
    }

    @Test func aGroupsRowIsSortedWhole() async throws {
        let group = ListCursor.Row("thr_19", group: ["thr_19", "thr_11", "thr_20"], id: .row("grp"))
        let window = try await window(.tab(.notifications), rows: [group] + rows("thr_24"))
        #expect(window.type("je"))
        try await waitUntil("the group is archived") { self.touched(window).count == 3 }
        #expect(Set(touched(window)) == ["thr_19", "thr_11", "thr_20"])
        #expect(isArchived("thr_11", in: window) && !isArchived("thr_24", in: window))
    }

    @Test func markingAGroupReadGoesByEveryMailInIt() async throws {
        var data = SampleData.bundled
        for index in data.threads.indices where ["thr_19", "thr_20"].contains(data.threads[index].id) {
            data.threads[index].unread = data.threads[index].id == "thr_20"
        }
        let group = ListCursor.Row("thr_19", group: ["thr_19", "thr_20"], id: .row("grp"))
        let window = try await window(.tab(.notifications), rows: [group], data: data)
        _ = window.type("j")
        // The mail on show is read; another in the group isn't.
        #expect(window.press(PressedKey(key: .types("u"), shift: true)) == [false])
        #expect(window.press(PressedKey(key: .types("i"), shift: true)) == [true])
        try await waitUntil("it is read") { window.store.lists.thread(id: "thr_20")?.unread == false }
        #expect(window.press(PressedKey(key: .types("u"), shift: true)) == [true])
    }

    @Test func aHeldKeyOnlyMoves() async throws {
        let window = try await window()
        _ = window.type("j")
        #expect(window.press(PressedKey(key: .types("j"), repeats: true)) == [true])
        #expect(window.cursor.chosen == .row("thr_2"))
        // Taken, so the Mac doesn't beep; and nothing done.
        #expect(window.press(PressedKey(key: .types("e"), repeats: true)) == [true])
        #expect(window.press(PressedKey(key: .types("?"), repeats: true)) == [true])
        #expect(window.press(PressedKey(key: .return, repeats: true)) == [true])
        #expect(window.desk.panel == nil && window.nav.reading == nil)
        try await Task.sleep(for: .milliseconds(100))
        #expect(!isArchived("thr_2", in: window))
    }

    @Test func inScreeningItIsTheNewestMailsSender() async throws {
        var data = SampleData.bundled
        let index = try #require(data.threads.firstIndex { $0.id == "thr_14" })
        data.threads[index].screened = true
        let group = ListCursor.Row("thr_5", group: ["thr_5", "thr_14"], id: .row("sender"))
        let window = try await window(.screening, rows: [group], data: data)
        #expect(!window.type("e") || window.cursor.target == nil)
        _ = window.type("j")
        #expect(!window.type("e"), "a sender is let in or blocked first")
        #expect(window.type("y"))
        try await waitUntil("they are let in") { !self.touched(window).isEmpty }
        #expect(touched(window) == ["thr_5"])
        #expect(try !thread("thr_5", in: window).screened)
    }

    // MARK: Snooze

    @Test func bAsksWhenAndADigitAnswers() async throws {
        let window = try await window()
        #expect(!window.type("b"), "nothing is chosen")
        #expect(window.type("jjb"))
        guard case .snooze(let snoozing)? = window.desk.panel else {
            Issue.record("it asks when")
            return
        }
        #expect(snoozing.target == .row(window.cursor.rows[1]))
        #expect(window.type("2"))
        #expect(window.desk.panel == nil)
        try await waitUntil("it waits") { window.store.lastAction != nil }
        #expect(try thread("thr_2", in: window).comeBackAt != nil)
        #expect(window.store.lastAction?.action == snoozing.choices[1].input)
        #expect(touched(window) == ["thr_2"])
    }

    @Test func snoozingTheOpenMailIsTheWindows() async throws {
        let window = try await window()
        window.nav.open("thr_1")
        #expect(window.type("bj"))
        guard case .snooze(let snoozing)? = window.desk.panel else {
            Issue.record("it asks when")
            return
        }
        #expect(snoozing.target == .open("thr_1") && snoozing.chosen == 1)
        #expect(window.press(PressedKey(key: .return)) == [true])
        #expect(window.done.map(\.action) == [snoozing.choices[1].input] && window.done.map(\.on) == ["thr_1"])
        #expect(window.desk.panel == nil && window.nav.reading == "thr_1", "Return was the panel's")
    }

    @Test func escLeavesItsMailAlone() async throws {
        let window = try await window()
        #expect(window.type("jb"))
        #expect(window.press(PressedKey(key: .escape)) == [true])
        #expect(window.desk.panel == nil && window.cursor.chosen == .row("thr_1"))
        #expect(window.store.lastAction == nil)
        // A click in the panel after it closed is no choice either.
        window.hand.snooze(.init(title: "Tomorrow", input: .done))
        #expect(window.done.isEmpty)
    }

    // MARK: Taking back

    @Test func zTakesBackOneThingAfterAnother() async throws {
        let window = try await window()
        _ = window.type("je")
        try await waitUntil("the first is archived") { self.touched(window) == ["thr_1"] }
        window.show(rows("thr_2", "thr_14"))
        _ = window.type("e")
        try await waitUntil("the second is archived") { self.touched(window) == ["thr_2"] }
        window.show(rows("thr_14"))
        #expect(window.cursor.chosen == .row("thr_14"))

        #expect(window.type("z"))
        try await waitUntil("the strip says the second is back") { window.store.undoneStep?.threadIDs == ["thr_2"] }
        #expect(!isArchived("thr_2", in: window) && isArchived("thr_1", in: window))
        window.show(rows("thr_2", "thr_14"))
        try await waitUntil("its row is chosen") { window.cursor.chosen == .row("thr_2") }

        #expect(window.type("z"))
        try await waitUntil("the first is back") { window.store.undoneStep?.threadIDs == ["thr_1"] }
        #expect(!isArchived("thr_1", in: window))
        #expect(window.beeps == 0)
        #expect(window.type("z"))
        try await waitUntil("there is no more") { window.beeps == 1 }
    }

    // MARK: Opening and moving

    @Test func returnOpensTheRowAndJGoesFromMailToMail() async throws {
        let window = try await window()
        #expect(window.press(PressedKey(key: .return)) == [false], "nothing is chosen")
        #expect(window.press(PressedKey(key: .down), PressedKey(key: .return)) == [true, true])
        #expect(window.nav.reading == "thr_1")
        #expect(window.type("j"))
        #expect(window.nav.reading == "thr_2")
        #expect(window.type("j"))
        #expect(window.nav.reading == "thr_14")
        #expect(!window.type("j"), "the list's end: the Mac beeps")
        #expect(window.nav.reading == "thr_14")
        #expect(window.type("ku"))
        #expect(window.nav.reading == nil)
        #expect(window.cursor.target?.mail == "thr_2")
    }

    /// As a click on the row does: the others in it have been seen too.
    @Test func openingAGroupMarksItsOtherMailsRead() async throws {
        var data = SampleData.bundled
        for index in data.threads.indices where ["thr_19", "thr_20", "thr_11"].contains(data.threads[index].id) {
            data.threads[index].unread = true
        }
        let group = ListCursor.Row("thr_19", group: ["thr_19", "thr_20"], id: .row("grp"))
        let window = try await window(.tab(.notifications), rows: [group] + rows("thr_11"), data: data)
        #expect(window.type("jo"))
        #expect(window.nav.reading == "thr_19")
        try await waitUntil("the other is read") { window.store.lists.thread(id: "thr_20")?.unread == false }
        // A mail alone is the reading page's to mark, once it shows.
        #expect(window.type("j"))
        #expect(window.nav.reading == "thr_11")
        try await Task.sleep(for: .milliseconds(100))
        #expect(try thread("thr_11", in: window).unread)
        #expect(window.store.lastAction == nil, "nothing to undo")
    }

    @Test func aDraftGoesOnInItsComposer() async throws {
        let draft = ListCursor.Row(id: .row("drf_1"), opens: .draft("drf_1"), threads: [])
        let window = try await window(.drafts, rows: [draft])
        #expect(window.type("jo"))
        #expect(window.composed == [.draft("drf_1")])
        #expect(window.nav.reading == nil)
        #expect(!window.type("e") && !window.type("r") && !window.type("b"))
    }

    @Test func spaceMovesThePageAndTheChoiceStaysBehind() async throws {
        let window = try await window()
        _ = window.type("j")
        #expect(window.press(PressedKey(key: .space)) == [true])
        #expect(
            window.scrolls == [nil, .page(down: true)], "J goes by what is in sight, so the page holds still for it")
        window.cursor.sees([.row("thr_14")])
        #expect(!window.type("e"), "its row is out of sight")
        // Where nothing moved, it is as it was; and a mail's own page is not the list.
        window.cursor.sees([.row("thr_1")])
        _ = window.type("j")
        window.hasMore = false
        #expect(window.press(PressedKey(key: .space)) == [false])
        window.cursor.sees([])
        #expect(window.cursor.target != nil)
        window.hasMore = true
        _ = window.type("o")
        #expect(window.press(PressedKey(key: .space)) == [true])
        #expect(window.cursor.target != nil)
    }

    /// Settings, or a page whose list isn't drawn yet: the rows on the cursor are the last list's.
    @Test func rowsOfThePageBeforeAreNotActedOn() async throws {
        let window = try await window()
        _ = window.type("j")
        window.nav.show(.pinned)
        #expect(!window.type("e") && !window.type("o") && !window.type("j"))
        #expect(window.press(PressedKey(key: .down)) == [true])
        #expect(window.scrolled == [.lines(down: true)], "an arrow moves the page")
        window.show(rows("thr_10"))
        #expect(window.type("j"))
        #expect(window.cursor.chosen == .row("thr_10"))
    }

    // MARK: Going places

    @Test func gAndALetterGoToAPlace() async throws {
        let window = try await window()
        #expect(window.type("gs"))
        #expect(window.nav.place == .pinned)
        #expect(window.type("gh"))
        #expect(window.nav.place == .tab(.home))
        // A letter that is no place is dropped, not done.
        window.show(rows("thr_1", "thr_2"))
        _ = window.type("j")
        #expect(window.type("g"))
        #expect(!window.type("e"))
        try await Task.sleep(for: .milliseconds(100))
        #expect(!isArchived("thr_1", in: window))
        // And the one after it is itself again.
        #expect(window.type("s"))
        try await waitUntil("it is pinned") { window.store.lists.thread(id: "thr_1")?.stack == .setAside }
        #expect(window.nav.place == .tab(.home))
    }

    @Test func goingWhereTheyAreClosesItsMail() async throws {
        let window = try await window()
        window.nav.open("thr_1")
        #expect(window.type("gp") == false)
        #expect(window.type("gs"))
        #expect(window.nav.place == .pinned && window.nav.reading == nil)
        // Home is as it was left, its mail open.
        #expect(window.type("gh"))
        #expect(window.nav.reading == "thr_1")
        #expect(window.type("gh"))
        #expect(window.nav.place == .tab(.home) && window.nav.reading == nil)
    }

    // MARK: Writing, searching, the list of the keys

    @Test func rAndCWriteAndSlashSearches() async throws {
        let window = try await window()
        window.nav.choose(profile: "inb_harbor")
        #expect(window.type("jrf"))
        #expect(window.composed == [.reply(threadId: "thr_1"), .forward(threadId: "thr_1")])
        #expect(window.type("c"))
        #expect(window.composed.last?.kind == .new && window.composed.last?.inboxId == "inb_harbor")
        #expect(window.type("/"))
        #expect(window.searches == 1)
        window.writes = false
        #expect(!window.type("c"))
        #expect(window.composed.count == 3)
    }

    /// ⌘N, ⌘R and the others, and Help's Keyboard Shortcuts, are about the same mail as the letters.
    @Test func theMenusAnswerTheChosenRowOrTheOpenMail() async throws {
        let window = try await window()
        window.nav.choose(profile: "inb_harbor")
        window.hand.commands.write?()
        #expect(window.composed.last?.kind == .new && window.composed.last?.inboxId == "inb_harbor")
        #expect(window.hand.commands.answers.isEmpty)
        window.hand.commands.answer(.reply)
        #expect(window.composed.count == 1, "nothing is chosen")
        _ = window.type("j")
        #expect(window.hand.commands.answers == [.reply, .replyAll, .forward])
        window.hand.commands.answer(.replyAll)
        #expect(window.composed.last == .reply(threadId: "thr_1", all: true))
        // An open mail's own: one with nobody else in it has no Reply All.
        window.nav.open("thr_2")
        _ = await window.store.open(threadID: "thr_2")
        let offered = window.store.answers(to: window.store.openMail("thr_2"))
        #expect(!offered.isEmpty && window.hand.commands.answers == offered)
        window.hand.commands.answer(.forward)
        #expect(window.composed.last == .forward(threadId: "thr_2"))
        window.hand.commands.showKeys?()
        #expect(window.desk.panel == .keys)
        window.writes = false
        #expect(window.hand.commands.write == nil && window.hand.commands.answers.isEmpty)
        #expect(window.hand.commands.showKeys != nil)
    }

    @Test func theListOfTheKeysTakesEveryKeyUntilItCloses() async throws {
        let window = try await window()
        #expect(window.type("j?"))
        #expect(window.desk.panel == .keys)
        #expect(window.type("ek"))
        #expect(window.desk.panel == .keys && window.cursor.chosen == .row("thr_1"))
        #expect(window.type("?"))
        #expect(window.desk.panel == nil)
        try await Task.sleep(for: .milliseconds(100))
        #expect(!isArchived("thr_1", in: window))
    }

    @Test func withTheLettersOffTheOtherKeysStay() async throws {
        let window = try await window()
        window.letters = false
        #expect(window.press(PressedKey(key: .down)) == [true])
        #expect(!window.type("e") && !window.type("j") && !window.type("?") && !window.type("g"))
        #expect(window.press(PressedKey(key: .return)) == [true])
        #expect(window.nav.reading == "thr_1")
        window.nav.back()
        #expect(window.press(PressedKey(key: .escape), PressedKey(key: .escape)) == [true, false])
    }

    // MARK: What a key finds

    /// One opened from an alert or a search, while a row is chosen in the list under it.
    @Test func anOpenMailIsReadOrUnreadByItself() async throws {
        var data = SampleData.bundled
        for index in data.threads.indices {
            if data.threads[index].id == "thr_1" { data.threads[index].unread = true }
            if data.threads[index].id == "thr_24" { data.threads[index].unread = false }
        }
        let window = try await window(data: data)
        _ = window.type("j")
        #expect(window.hand.place.unread)
        window.nav.open("thr_24")
        #expect(!window.hand.place.unread)
        #expect(window.press(PressedKey(key: .types("u"), shift: true)) == [true])
        #expect(window.done.map(\.action) == [.unread] && window.done.map(\.on) == ["thr_24"])
    }

    @Test func onToReplyARowSaysWhoOwesTheAnswer() async throws {
        var data = SampleData.bundled
        let mine = try #require(data.threads.firstIndex { $0.id == "thr_7" })
        data.threads[mine].stack = .replyLater
        data.threads[mine].answerOwedBy = .them
        let window = try await window(.toReply, rows: rows("thr_16", "thr_32", "thr_7"), data: data)
        _ = window.type("j")
        #expect(window.hand.place.owedBy == .you)
        _ = window.type("j")
        #expect(window.hand.place.owedBy == .them)
        #expect(window.type("r"))
        #expect(window.composed == [.nudge(threadId: "thr_32")])
        // Put there by the person, it is theirs to answer when they like.
        _ = window.type("j")
        #expect(window.hand.place.owedBy == nil)
        // Elsewhere nobody owes anything the keys go by.
        let home = try await self.window(rows: rows("thr_32"))
        _ = home.type("j")
        #expect(home.hand.place.owedBy == nil)
    }
}
