import SwiftUI
import Testing

@testable import UsualMailKit
@testable import UsualMailUI

/// Which mails are picked as the person picks and their list changes (`ListPicks`).
@MainActor
struct ListPicksTests {
    private typealias Row = ListCursor.Row

    private static let home = ScrollPlaces.Key(place: .tab(.home), inbox: nil)

    /// A row of one mail named as itself, or of a group: "g(xyz)" is the row `g` of the mails x, y and z.
    private func rows(_ words: String...) -> [Row] {
        words.map { word in
            guard let open = word.firstIndex(of: "(") else { return Row(word, id: .row(word)) }
            let group = word[word.index(after: open)...].dropLast().map(String.init)
            return Row(group[0], group: group, id: .row(String(word[..<open])))
        }
    }

    private func picks(_ threads: String = "abcdefgh") -> ListPicks {
        let picks = ListPicks()
        show(threads, in: picks)
        return picks
    }

    private func show(_ threads: String, in picks: ListPicks) {
        picks.show(threads.map { Row(String($0), id: .row(String($0))) }, in: Self.home)
    }

    private func row(_ name: String) -> ListRowID { .row(name) }

    // MARK: One by one

    @Test func nothingIsPickedUntilAsked() {
        let picks = picks()
        #expect(!picks.isPicking && !picks.isAll && picks.ids.isEmpty && picks.end == nil)
        #expect(!picks.clear(), "nothing to let go")
    }

    @Test func aRowIsPickedAndLetGo() {
        let picks = picks()
        picks.toggle(row("c"))
        picks.toggle(row("a"))
        #expect(picks.ids == ["a", "c"], "in the list's order, not the order picked")
        #expect(picks.holds(row("a")) && picks.holds(row("c")) && !picks.holds(row("b")))
        picks.toggle(row("c"))
        #expect(picks.ids == ["a"])
        picks.toggle(row("a"))
        #expect(!picks.isPicking && picks.end == nil)
        picks.toggle(row("nowhere"))
        #expect(!picks.isPicking, "a row the list doesn't have")
    }

    @Test func lettingEverythingGo() {
        let picks = picks()
        picks.toggle(row("a"))
        #expect(picks.clear())
        #expect(!picks.isPicking && picks.ids.isEmpty && picks.end == nil)
        // The next stretch starts afresh.
        picks.stretch(to: row("d"))
        #expect(picks.ids == ["d"])
    }

    @Test func aDraftIsNoMailToPick() {
        let picks = ListPicks()
        picks.show(
            rows("a", "b") + [Row(id: row("draft"), opens: .draft("draft"), threads: [])], in: Self.home)
        picks.toggle(row("draft"))
        #expect(!picks.isPicking)
        picks.pickAll()
        #expect(picks.ids == ["a", "b"] && picks.isAll)
    }

    // MARK: Many

    @Test func everyRowUpToAnotherEitherWay() {
        let picks = picks()
        picks.toggle(row("d"))
        picks.stretch(to: row("f"))
        #expect(picks.ids == ["d", "e", "f"] && picks.end == row("f"))
        // Nearer, past the start and back: always from the row it began on.
        picks.stretch(to: row("e"))
        #expect(picks.ids == ["d", "e"])
        picks.stretch(to: row("b"))
        #expect(picks.ids == ["b", "c", "d"])
    }

    @Test func aStretchKeepsWhatWasPickedBefore() {
        let picks = picks()
        picks.toggle(row("b"))
        picks.toggle(row("e"))
        picks.stretch(to: row("g"))
        #expect(picks.ids == ["b", "e", "f", "g"])
        picks.stretch(to: row("a"))
        #expect(picks.ids == ["a", "b", "c", "d", "e"])
        // Shrunk again, what the stretch alone had picked goes, b not.
        picks.stretch(to: row("d"))
        #expect(picks.ids == ["b", "d", "e"])
    }

    @Test func aStretchThatBeganByLettingGoLetsGo() {
        let picks = picks()
        picks.pickAll()
        picks.toggle(row("c"))
        picks.stretch(to: row("e"))
        #expect(picks.ids == ["a", "b", "f", "g", "h"])
        picks.stretch(to: row("d"))
        #expect(picks.ids == ["a", "b", "e", "f", "g", "h"])
    }

    @Test func aStretchWithNoRowToggledStartsWhereTheKeysAre() {
        let first = picks()
        first.stretch(to: row("d"), from: row("b"))
        #expect(first.ids == ["b", "c", "d"])
        // Once begun, it goes on from its own start.
        first.stretch(to: row("e"), from: row("h"))
        #expect(first.ids == ["b", "c", "d", "e"])
        // The start may have gone from the list.
        let second = picks()
        second.stretch(to: row("d"), from: row("nowhere"))
        #expect(!second.isPicking)
        second.stretch(to: row("d"), from: row("c"))
        #expect(second.ids == ["c", "d"])
    }

    @Test func theRowAStretchBeganOnMayGo() {
        let picks = picks("abcdef")
        picks.toggle(row("c"))
        picks.stretch(to: row("d"))
        show("abdef", in: picks)
        #expect(picks.ids == ["d"])
        // From there on a new stretch, keeping what is picked.
        picks.stretch(to: row("f"))
        #expect(picks.ids == ["d", "f"])
    }

    @Test func allOfThemAndThenNewMail() {
        let picks = picks("abc")
        picks.pickAll()
        #expect(picks.isAll && picks.ids == ["a", "b", "c"])
        show("nabc", in: picks)
        #expect(!picks.isAll && picks.ids == ["a", "b", "c"], "mail that came later wasn't picked")
        picks.pickAll()
        #expect(picks.isAll && picks.ids == ["n", "a", "b", "c"])
        picks.toggle(row("a"))
        #expect(!picks.isAll)
        ListPicks().pickAll()
        let empty = self.picks("")
        empty.pickAll()
        #expect(!empty.isAll && !empty.isPicking)
    }

    @Test func aSectionJoinsWhatIsPicked() {
        let picks = picks()
        picks.toggle(row("e"))
        picks.pick([row("a"), row("b"), row("nowhere")])
        #expect(picks.ids == ["a", "b", "e"])
        // What comes next is a stretch of its own, which keeps them.
        picks.stretch(to: row("g"))
        #expect(picks.ids == ["a", "b", "e", "g"])
        picks.clear()
        picks.toggle(row("c"))
        picks.pickAll()
        picks.stretch(to: row("d"))
        #expect(picks.isAll)
    }

    // MARK: The list changes

    @Test func aMailThatMovesStaysPickedAndOneThatGoesIsLetGo() {
        let picks = ListPicks()
        func show(new: String, seen: String) {
            picks.show(
                new.map { Row(String($0), id: .row(String($0), section: "New")) }
                    + seen.map { Row(String($0), id: .row(String($0), section: "Seen")) }, in: Self.home)
        }
        show(new: "abc", seen: "xy")
        picks.toggle(.row("a", section: "New"))
        picks.toggle(.row("b", section: "New"))
        show(new: "c", seen: "axy")
        #expect(picks.ids == ["a"])
        #expect(picks.picked == [.row("a", section: "Seen")])
        // Back later, it isn't picked by itself.
        show(new: "bc", seen: "axy")
        #expect(picks.ids == ["a"])
        show(new: "bc", seen: "xy")
        #expect(!picks.isPicking)
    }

    @Test func anotherListStartsWithNothingPicked() {
        let picks = picks()
        picks.toggle(row("a"))
        picks.show(rows("a", "b"), in: ScrollPlaces.Key(place: .tab(.home), inbox: "inb_1"))
        #expect(!picks.isPicking && picks.list?.inbox == "inb_1")
        picks.toggle(row("a"))
        picks.show(rows("a", "b"), in: ScrollPlaces.Key(place: .pinned, inbox: nil))
        #expect(!picks.isPicking)
    }

    @Test func aGroupIsPickedWhole() {
        let picks = ListPicks()
        picks.show(rows("a", "g(xyz)", "b"), in: Self.home)
        picks.toggle(row("g"))
        #expect(picks.ids == ["x", "y", "z"] && picks.picked == [row("g")])
        // Mail that joins it later isn't what the person picked, and one that leaves it stays theirs.
        picks.show(rows("z", "a", "g(nxy)", "b"), in: Self.home)
        #expect(picks.ids == ["z", "x", "y"])
        #expect(picks.picked == [row("z"), row("g")])
        picks.toggle(row("g"))
        #expect(picks.ids == ["z"])
    }

    // MARK: The mails

    @Test func theMailsAreAsTheStoreHasThemNow() async throws {
        let store = try await heldStore()
        let first = store.lists.home(inbox: nil).prefix(3).map(\.id)
        let picks = ListPicks()
        picks.show(first.map { Row($0, id: .row($0)) }, in: Self.home)
        #expect(picks.mails(in: store).isEmpty)
        picks.toggle(row(first[2]))
        picks.toggle(row(first[0]))
        #expect(picks.mails(in: store).map(\.id) == [first[0], first[2]])
        #expect(picks.mails(in: store).first == store.lists.thread(id: first[0]))
    }

    /// Search's results and a sender's page show mail that is in none of the lists.
    @Test func aListOfItsOwnMailSaysWhatItIs() async throws {
        let store = try await heldStore()
        var done = try #require(store.lists.thread(id: "thr_1"))
        done.done = true
        let mail = done
        let picks = ListPicks()
        picks.show([Row("thr_1", id: .row("thr_1"))], in: ScrollPlaces.Key(place: .search, inbox: nil)) { id in
            id == "thr_1" ? mail : nil
        }
        picks.pickAll()
        #expect(picks.mails(in: store) == [mail])
    }

    @MainActor
    private final class Told {
        var times = 0
    }

    /// Done to the mails it is about, here a Tasks row whole though one of its mails was picked, and told to a list
    /// that doesn't follow by itself.
    @Test func whatIsDoneLetsThemGoAndTheListHearsOfIt() async throws {
        let store = try await MailStore.sample(.bundled, keepsActions: true)
        let index = TaskRowIndex(
            store.lists, today: CalendarDay(store.now, in: .gmt), now: store.now, tasks: true)
        let (picks, told) = (ListPicks(), Told())
        picks.show(rows("thr_20", "thr_1"), in: Self.home, acted: { told.times += 1 })
        picks.act(.notTask, in: store, index: index)
        picks.toggle(row("thr_20"))
        picks.act(.notTask, in: store, index: index)
        #expect(!picks.isPicking)
        try await waitUntil("the list hears of it") { told.times > 0 }
        #expect(told.times == 1, "with nothing picked there was nothing to do")
        #expect(store.lastAction?.records.map(\.threadId) == ["thr_25", "thr_20"])
    }
}
