import SwiftUI
import Testing

@testable import UsualMailUI

/// Which row the keys are on as the list, the person and their mail move (`ListCursor`).
@MainActor
struct ListCursorTests {
    private typealias Row = ListCursor.Row

    private static let home = ScrollPlaces.Key(place: .tab(.home), inbox: nil)

    private func row(_ thread: String, section: String? = nil) -> Row {
        Row(thread, id: .row(thread, section: section))
    }

    /// A list of `threads`, one row each, with `sight` in sight.
    private func cursor(_ threads: String = "abcdefgh", sight: String = "abc", settlesAfter: Duration = .seconds(60))
        -> ListCursor
    {
        let cursor = ListCursor(settlesAfter: settlesAfter)
        show(threads, in: cursor)
        cursor.sees(sight.map { .row(String($0)) })
        return cursor
    }

    private func show(_ threads: String, in cursor: ListCursor) {
        cursor.show(threads.map { row(String($0)) }, in: Self.home)
    }

    // MARK: From row to row

    @Test func nothingIsChosenUntilAKeyIsUsed() {
        let cursor = cursor()
        #expect(cursor.chosen == nil && cursor.target == nil && cursor.reveal == nil)
    }

    @Test func theFirstPressTakesTheFirstRowInSightEitherWay() {
        for step in [1, -1] {
            let cursor = cursor(sight: "dc")
            #expect(cursor.move(step))
            #expect(cursor.chosen == .row("c") && cursor.target == row("c"))
        }
        // A list that hasn't said yet what is in sight starts at its first.
        let fresh = cursor(sight: "")
        #expect(fresh.move(1))
        #expect(fresh.chosen == .row("a"))
        #expect(!cursor("").move(1), "nothing to choose")
    }

    @Test func thenRowByRowToBothEnds() {
        let cursor = cursor("abc")
        _ = cursor.move(1)
        #expect(!cursor.move(-1), "at the first")
        #expect(cursor.chosen == .row("a"))
        #expect(cursor.move(1) && cursor.move(1))
        #expect(cursor.chosen == .row("c"))
        #expect(!cursor.move(1), "at the last")
        #expect(cursor.chosen == .row("c"))
        #expect(cursor.move(-1))
        #expect(cursor.chosen == .row("b"))
    }

    /// The next row that way comes into view too, only as far as it takes; the ends keep the list's own margins.
    @Test func theListScrollsToWhatComesNext() {
        let cursor = cursor("abcd")
        _ = cursor.move(1)
        #expect(cursor.reveal == .init(id: .row("a"), anchor: .bottom, turn: 1))
        _ = cursor.move(1)
        #expect(cursor.reveal == .init(id: .row("c"), anchor: nil, turn: 2))
        _ = cursor.move(1)
        #expect(cursor.reveal == .init(id: .row("d"), anchor: nil, turn: 3))
        _ = cursor.move(1)
        #expect(cursor.reveal == .init(id: .row("d"), anchor: .top, turn: 4))
        _ = cursor.move(-1)
        #expect(cursor.reveal == .init(id: .row("b"), anchor: nil, turn: 5))
    }

    // MARK: Out of sight

    @Test func aLetterNeverActsOnARowTheyScrolledAway() {
        let cursor = cursor()
        _ = cursor.move(1)
        _ = cursor.move(1)
        // On its way into view it is theirs, whatever the list says is in sight meanwhile.
        cursor.sees([.row("d")])
        #expect(cursor.target == row("b"))
        cursor.scrolledByHand()
        #expect(cursor.target == nil)
        #expect(cursor.chosen == .row("b"), "still marked, where it is")
        // In sight again, it is theirs again.
        cursor.sees([.row("b"), .row("c")])
        #expect(cursor.target == row("b"))
        // Elsewhere, the next key starts there.
        cursor.sees([.row("f"), .row("e")])
        #expect(cursor.move(1))
        #expect(cursor.chosen == .row("e"))
    }

    // MARK: Rows that go and move

    @Test func theNextRowTakesThePlaceOfOneTheyActedOn() {
        let cursor = cursor()
        _ = cursor.move(1)
        _ = cursor.move(1)
        cursor.acted(on: row("b"))
        show("acdefgh", in: cursor)
        #expect(cursor.chosen == .row("c") && cursor.target == row("c"))
        // At the end of the list, the one before.
        show("ac", in: cursor)
        cursor.acted(on: row("c"))
        show("a", in: cursor)
        #expect(cursor.chosen == .row("a"))
        cursor.acted(on: row("a"))
        show("", in: cursor)
        #expect(cursor.chosen == nil && cursor.target == nil)
    }

    @Test func rowsComingInAboveDontMoveThePlace() {
        let cursor = cursor()
        _ = cursor.move(1)
        _ = cursor.move(1)
        cursor.acted(on: row("b"))
        // Two new ones above, as it goes: the one that was under it, not the one now third.
        show("xyacdefgh", in: cursor)
        #expect(cursor.chosen == .row("c"))
    }

    @Test func aRowThatMovesByItselfKeepsTheChoice() {
        let cursor = cursor()
        _ = cursor.move(1)
        _ = cursor.move(1)
        // Newer mail came into it.
        show("bacdefgh", in: cursor)
        #expect(cursor.chosen == .row("b") && cursor.target == row("b"))
        // Read on the phone, it is in the list's other section.
        cursor.show([row("a"), row("c"), row("b", section: "Seen")], in: Self.home)
        #expect(cursor.chosen == .row("b", section: "Seen"))
        #expect(cursor.target == row("b", section: "Seen"))
    }

    /// Archived on the phone, or sorted elsewhere: a letter pressed at that moment acts on nothing.
    @Test func aRowThatGoesByItselfLeavesNothingChosen() {
        let cursor = cursor()
        _ = cursor.move(1)
        _ = cursor.move(1)
        show("acdefgh", in: cursor)
        #expect(cursor.chosen == nil && cursor.target == nil)
        // The place stays: the next key takes the row that came in its place.
        #expect(cursor.move(1))
        #expect(cursor.chosen == .row("c"))
    }

    @Test func aMailTheyReadPassesTheChoiceOn() {
        let cursor = cursor()
        _ = cursor.move(1)
        _ = cursor.move(1)
        cursor.opened("b")
        #expect(cursor.chosen == .row("b"))
        // It moved to what they have seen; the next unread is theirs.
        cursor.show([row("a"), row("c"), row("b", section: "Seen")], in: Self.home)
        #expect(cursor.chosen == .row("c") && cursor.target == row("c"))
    }

    @Test func aRowStillThereAfterwardsIsTheirsAgain() async throws {
        let cursor = cursor(settlesAfter: .milliseconds(30))
        _ = cursor.move(1)
        _ = cursor.move(1)
        // Made a task, it stays where it is; minutes later a new mail brings it up.
        cursor.acted(on: row("b"))
        await cursor.settling?.value
        show("bacdefgh", in: cursor)
        #expect(cursor.chosen == .row("b"))

        // Open, it is being read however long; back in the list, it settles.
        cursor.opened("b")
        try await Task.sleep(for: .milliseconds(150))
        show("acbdefgh", in: cursor)
        #expect(cursor.chosen == .row("b"), "the same row, wherever it is")
        cursor.showAgain()
        await cursor.settling?.value
        cursor.show([row("b", section: "New"), row("a"), row("c")], in: Self.home)
        #expect(cursor.chosen == .row("b", section: "New"))
    }

    @Test func whileItIsOpenItsPlaceIsWhereTheListGoesOn() async throws {
        let cursor = cursor(settlesAfter: .milliseconds(30))
        _ = cursor.move(1)
        _ = cursor.move(1)
        cursor.acted(on: row("b"))
        cursor.opened("b")
        try await Task.sleep(for: .milliseconds(150))
        cursor.show([row("a"), row("c"), row("b", section: "Seen")], in: Self.home)
        #expect(cursor.chosen == .row("c"))
    }

    // MARK: Opening

    @Test func openingWithTheMousePutsTheMarkAwayAndKeepsThePlace() {
        let cursor = cursor(sight: "cdef")
        _ = cursor.move(1)
        #expect(cursor.chosen == .row("c"))
        cursor.opened("e")
        #expect(cursor.chosen == nil && cursor.target == nil)
        #expect(cursor.move(1))
        #expect(cursor.chosen == .row("e"), "the first key says where they are")
        #expect(cursor.move(1))
        #expect(cursor.chosen == .row("f"))
        // A mail from elsewhere, a search or an alert, is no place in this list.
        cursor.opened("zz")
        #expect(cursor.chosen == .row("f"))
    }

    @Test func fromTheOpenMailTheKeysGoOnThroughTheList() {
        let cursor = cursor("abcd", sight: "abcd")
        cursor.opened("b")
        #expect(cursor.walk(1, from: "b") == row("c"))
        cursor.opened("c")
        #expect(cursor.chosen == .row("c") && cursor.target == row("c"), "the list will show it")
        #expect(cursor.walk(1, from: "c") == row("d"))
        #expect(cursor.walk(1, from: "d") == nil)
        #expect(cursor.walk(-1, from: "a") == nil)
        #expect(cursor.walk(1, from: "zz") == nil)
        // Read, each passes its place on, so back in the list the next one is theirs.
        cursor.show([row("a"), row("d"), row("c", section: "Seen")], in: Self.home)
        #expect(cursor.chosen == .row("d"))
    }

    /// The list is still leaving the card as the mail opened from it is marked read, and goes to its other section.
    @Test func fromAMailThatWentAsItWasReadTheKeysGoOnFromItsPlace() {
        let seen = [row("s", section: "Seen"), row("t", section: "Seen")]
        func opened() -> ListCursor {
            let cursor = ListCursor()
            cursor.show([row("a"), row("b"), row("c")] + seen, in: Self.home)
            cursor.opened("b")
            cursor.show([row("a"), row("c"), row("b", section: "Seen")] + seen, in: Self.home)
            return cursor
        }
        #expect(opened().walk(1, from: "b") == row("c"))
        #expect(opened().walk(-1, from: "b") == row("a"))
        // The list changes once more meanwhile.
        let twice = opened()
        twice.show([row("n"), row("a"), row("c"), row("b", section: "Seen")] + seen, in: Self.home)
        #expect(twice.walk(1, from: "b") == row("c"))
        #expect(twice.walk(1, from: "c") == row("b", section: "Seen"), "from there on as the rows are")

        // The last new one: on to what they have seen, or back, never to itself.
        func last() -> ListCursor {
            let cursor = ListCursor()
            cursor.show([row("a"), row("b")] + seen, in: Self.home)
            cursor.opened("b")
            cursor.show([row("a"), row("b", section: "Seen")] + seen, in: Self.home)
            return cursor
        }
        #expect(last().walk(1, from: "b") == seen[0])
        #expect(last().walk(-1, from: "b") == row("a"))
        // The only one there is.
        let alone = ListCursor()
        alone.show([row("b")], in: Self.home)
        alone.opened("b")
        alone.show([row("b", section: "Seen")], in: Self.home)
        #expect(alone.walk(1, from: "b") == nil && alone.walk(-1, from: "b") == nil)
    }

    @Test func aGroupsRowIsEveryMailInIt() {
        let group = Row("g1", group: ["g1", "g2", "g3"], id: .row("grp"))
        let cursor = ListCursor()
        cursor.show([row("a"), group, row("b")], in: Self.home)
        #expect(group.mail == "g1")
        #expect(cursor.walk(1, from: "g3") == row("b"))
        #expect(cursor.walk(-1, from: "b") == group)
        cursor.opened("g2")
        #expect(cursor.chosen == .row("grp"))
        #expect(Row(id: .row("d"), opens: .draft("d"), threads: []).mail == nil)
    }

    // MARK: Undo

    @Test func whatAnUndoBringsBackIsChosen() {
        let cursor = cursor()
        cursor.returned(["d"])
        #expect(cursor.chosen == .row("d"), "it is in the list already")
        // It comes with the list's next change.
        cursor.returned(["x", "y"])
        #expect(cursor.chosen == .row("d"))
        show("abxcdefgh", in: cursor)
        #expect(cursor.chosen == .row("x") && cursor.target == row("x"))
        // One that isn't of this list changes nothing here, then or later.
        cursor.returned(["zz"])
        show("abcdefgh", in: cursor)
        let chosen = cursor.chosen
        show("zzabcdefgh", in: cursor)
        cursor.show([row("zz")] + "abcdefgh".map { row(String($0)) }, in: Self.home)
        #expect(cursor.chosen == chosen)
    }

    // MARK: Putting it away

    @Test func escPutsTheMarkAwayAndTheNextKeyFindsThePlace() {
        let cursor = cursor()
        _ = cursor.move(1)
        _ = cursor.move(1)
        #expect(cursor.hide())
        #expect(cursor.chosen == nil && cursor.target == nil)
        #expect(!cursor.hide(), "nothing left to put away")
        #expect(cursor.move(1))
        #expect(cursor.chosen == .row("b"))
    }

    @Test func backFromAMailItsRowIsInSight() {
        let cursor = cursor()
        cursor.showAgain()
        #expect(cursor.reveal == nil, "no key was used")
        _ = cursor.move(1)
        _ = cursor.move(1)
        cursor.showAgain()
        #expect(cursor.reveal == .init(id: .row("b"), anchor: nil, turn: 3))
        cursor.scrolledByHand()
        cursor.showAgain()
        #expect(cursor.reveal?.turn == 3, "where they scrolled to is theirs")
    }

    @Test func anotherListStartsAfresh() {
        let cursor = cursor(sight: "b")
        _ = cursor.move(1)
        #expect(cursor.chosen == .row("b"))
        cursor.show([row("a"), row("b")], in: .init(place: .pinned, inbox: nil))
        #expect(cursor.chosen == nil && cursor.target == nil)
        // What was in sight there isn't here.
        _ = cursor.move(1)
        #expect(cursor.chosen == .row("a"))
        // The same place in another profile is another list.
        cursor.show([row("a"), row("b")], in: .init(place: .pinned, inbox: "inb_harbor"))
        #expect(cursor.chosen == nil)
    }

    // MARK: The Feed

    /// What a Feed on its own would say and be told.
    @MainActor
    private final class Feed {
        var top: ListRowID?
        var startsAt: [ListRowID] = []

        init(top: String) {
            self.top = .row(top)
        }
    }

    /// The Feed's own top says which post the keys are on: none is drawn chosen.
    @Test func inTheFeedTheKeysAreOnThePostAtTheTop() {
        let cursor = ListCursor()
        let feed = Feed(top: "b")
        let posts = "abcd".map { row(String($0)) }
        cursor.show(posts, in: Self.home, atTop: { feed.top })
        #expect(cursor.target == row("b") && cursor.chosen == nil)
        #expect(cursor.move(1))
        #expect(cursor.target == row("c") && cursor.chosen == nil, "on its way to the top")
        #expect(cursor.reveal == .init(id: .row("c"), anchor: .top, turn: 1))
        cursor.scrolledByHand()
        feed.top = .row("a")
        #expect(cursor.target == row("a"))
        // From the first post's middle, back to its start.
        #expect(cursor.move(-1))
        #expect(cursor.reveal == .init(id: .row("a"), anchor: .top, turn: 2))
        #expect(cursor.move(1) && cursor.move(1) && cursor.move(1))
        #expect(!cursor.move(1), "the last")
        feed.top = nil
        cursor.scrolledByHand()
        #expect(cursor.target == nil, "before the first post, or in an empty Feed")
    }

    /// Reading on from mail to mail, the keys tell the Feed where to be when it comes back, rather than scroll it then.
    @Test func theFeedComesBackWhereTheKeysReadOnTo() {
        let cursor = ListCursor()
        let feed = Feed(top: "b")
        cursor.show("abcd".map { row(String($0)) }, in: Self.home, atTop: { feed.top }) { feed.startsAt.append($0) }
        #expect(cursor.move(1))
        #expect(feed.startsAt.isEmpty && cursor.reveal?.turn == 1, "on screen it scrolls")
        cursor.opened("c")
        #expect(cursor.walk(1, from: "c") == row("d") && cursor.walk(1, from: "d") == nil)
        #expect(feed.startsAt == [.row("d")])
        let asked = cursor.reveal
        cursor.showAgain()
        #expect(cursor.reveal == asked && cursor.target == row("d"))
    }

    @Test func theNextPostComesUpForOneTheyArchived() {
        let cursor = ListCursor()
        let posts = "abcd".map { row(String($0)) }
        cursor.show(posts, in: Self.home, atTop: { .row("b") })
        cursor.acted(on: row("b"))
        #expect(cursor.reveal == nil)
        cursor.show([posts[0], posts[2], posts[3]], in: Self.home, atTop: { .row("c") })
        #expect(cursor.reveal == .init(id: .row("c"), anchor: .top, turn: 1))
        #expect(cursor.target == row("c"))
        // One that goes by itself moves nothing under their eyes, nor one they scrolled on from.
        cursor.show([posts[0], posts[3]], in: Self.home, atTop: { .row("d") })
        #expect(cursor.reveal?.turn == 1)
        #expect(cursor.target == row("d"))
        cursor.acted(on: row("d"))
        cursor.scrolledByHand()
        cursor.show([posts[0]], in: Self.home, atTop: { .row("a") })
        #expect(cursor.reveal?.turn == 1)
    }
}
