import SwiftUI
import Testing
import UsualMailKit

@testable import UsualMailUI

/// What a press does in a list whose rows can be picked: the row's (`RowPress`, `PressesRow`), its picture's
/// (`pickMark`), the finger's way from a picture (`PickDrag`), a drag of a picked row (`Carried`); and how the bar says
/// how many.
@MainActor
struct PickPressTests {
    @Test func aClickOpensAndTheKeysHeldPick() {
        func press(shift: Bool = false, command: Bool = false, picking: Bool = false, pointer: Bool) -> RowPress {
            .of(shift: shift, command: command, picking: picking, pointer: pointer)
        }
        for picking in [false, true] {
            #expect(press(picking: picking, pointer: true) == .open, "whatever is picked")
            #expect(press(command: true, picking: picking, pointer: true) == .toggle)
            #expect(press(shift: true, picking: picking, pointer: true) == .stretch)
            #expect(press(shift: true, command: true, picking: picking, pointer: true) == .stretch)
        }
        // A finger: once something is picked, a tap goes on picking.
        #expect(press(pointer: false) == .open && press(picking: true, pointer: false) == .toggle)
    }

    // MARK: Press and drag

    private static let frames: [ListRowID: CGRect] = Dictionary(
        uniqueKeysWithValues: (0..<4).map {
            (.row("\($0)"), CGRect(x: 16, y: 40 + CGFloat($0) * 76, width: 348, height: 52))
        })

    /// `side` is how wide a row's picture is: 16 points at the design's text size, more with larger text.
    private func picture(_ x: CGFloat, _ y: CGFloat, side: CGFloat = 16) -> ListRowID? {
        PickDrag.picture(at: CGPoint(x: x, y: y), side: side, in: Self.frames)
    }

    @Test func aPressOnAPictureBeginsAndOneBesideItDoesnt() {
        // The picture is at the row's top left; from the list's edge to a little past it counts.
        #expect(picture(24, 48) == .row("0") && picture(0, 48) == .row("0"))
        let across = PickDrag.across(side: 16)
        #expect(picture(across, 48) == .row("0") && picture(across + 1, 48) == nil)
        #expect(picture(24, 40 - 10) == .row("0") && picture(24, 40 - 11) == nil)
        #expect(picture(24, 40 + 34) == .row("0") && picture(24, 40 + 35) == nil, "under it are the row's words")
        #expect(picture(24, 40 + 76 * 3) == .row("3") && picture(24, 900) == nil)
        #expect(PickDrag.picture(at: .zero, side: 16, in: [:]) == nil)
        // A larger picture, with larger text, counts as far across and down as it is drawn.
        #expect(PickDrag.across(side: 38) == across + 22)
        #expect(picture(across + 22, 48, side: 38) == .row("0") && picture(across + 23, 48, side: 38) == nil)
        #expect(picture(24, 40 + 56, side: 38) == .row("0") && picture(24, 40 + 57, side: 38) == nil)
    }

    @Test func theFingerIsOnTheRowNearestToIt() {
        func row(_ y: CGFloat) -> ListRowID? { PickDrag.row(at: y, in: Self.frames) }
        #expect(row(40) == .row("0") && row(92) == .row("0") && row(116) == .row("1"))
        #expect(row(-300) == .row("0") && row(5_000) == .row("3"))
        // Between two, the nearer one.
        #expect(row(100) == .row("0") && row(110) == .row("1"))
        #expect(PickDrag.row(at: 40, in: [:]) == nil)
        // By its edge, not its middle: a row may be tall.
        let uneven: [ListRowID: CGRect] = [
            .row("tall"): CGRect(x: 0, y: 0, width: 300, height: 100),
            .row("low"): CGRect(x: 0, y: 150, width: 300, height: 40),
        ]
        #expect(PickDrag.row(at: 120, in: uneven) == .row("tall"))
    }

    @Test func theListScrollsOnAtItsEndsFasterTheNearer() {
        func speed(_ y: CGFloat) -> CGFloat { PickDrag.speed(at: y, from: 100, to: 700) }
        #expect(speed(400) == 0 && speed(172) == 0 && speed(628) == 0)
        #expect(speed(136) == -450 && speed(664) == 450)
        #expect(speed(100) == -900 && speed(700) == 900)
        #expect(speed(0) == -900 && speed(900) == 900, "past the end no faster")
    }

    @MainActor
    @Observable
    fileprivate final class Shown {
        var names = ["a", "b", "c", "d"]
    }

    private struct PlacedRows: View {
        let shown: Shown

        var body: some View {
            ScrollView {
                LazyVStack(spacing: 0) {
                    ForEach(shown.names, id: \.self) { name in
                        Color.gray.frame(height: 40).modifier(PlacedRow(row: .row(name))).transition(.blurReveal)
                    }
                }
                .coordinateSpace(.named(PickDrag.space))
                .animation(Motion.move, value: shown.names)
            }
        }
    }

    /// Rows that go and come back, their mail's archiving undone, are where the finger finds them.
    @Test(arguments: [false, true]) func rowsThatComeBackAreFoundAgain(onceGone: Bool) async throws {
        let (picks, shown) = (ListPicks(), Shown())
        let window = ClickedWindow(PlacedRows(shown: shown).environment(\.listPicks, picks), width: 200, height: 300)
        defer { window.close() }
        let all: [ListRowID: CGFloat] = [.row("a"): 0, .row("b"): 40, .row("c"): 80, .row("d"): 120]
        try await waitUntil("each is where it is") { picks.frames.mapValues(\.minY) == all }
        shown.names = ["d"]
        try await waitUntil("the last is at the top") { picks.frames[.row("d")]?.minY == 0 }
        if onceGone { try await waitUntil("the others are gone") { picks.frames.count == 1 } }
        shown.names = ["a", "b", "c", "d"]
        try await waitUntil("all are back") { picks.frames.mapValues(\.minY) == all }
        try await Task.sleep(for: .milliseconds(600))
        #expect(picks.frames.mapValues(\.minY) == all, "whatever was still leaving")
    }

    private struct PageOfOneRow: View {
        let shown: Shown

        var body: some View {
            ZStack(alignment: .top) {
                Color.gray.frame(height: 40).modifier(PlacedRow(row: .row("a")))
                    .id(shown.names.count).transition(.opacity)
            }
            .frame(maxHeight: .infinity, alignment: .top)
            .coordinateSpace(.named(PickDrag.space))
            .animation(.linear(duration: 0.2), value: shown.names)
        }
    }

    /// One page gives way to another of the same list: its row is there already when the old page's goes.
    @Test func aRowOnThePageThatComesIsFoundWhenTheOldPageHasGone() async throws {
        let (picks, shown) = (ListPicks(), Shown())
        let window = ClickedWindow(PageOfOneRow(shown: shown).environment(\.listPicks, picks), width: 200, height: 300)
        defer { window.close() }
        try await waitUntil("it is where it is") { picks.frames[.row("a")] != nil }
        let old = try #require(picks.places[.row("a")])
        shown.names = ["a"]
        try await waitUntil("the new page's row is") { picks.places[.row("a")].map { $0 !== old } ?? false }
        try await Task.sleep(for: .milliseconds(600))
        #expect(picks.frames[.row("a")] != nil)
    }

    // MARK: Dragging a picked row

    @Test func aPickedRowCarriesAllThatIsPicked() {
        let picks = ListPicks()
        picks.show(
            ["a", "b", "c"].map { ListCursor.Row($0, id: .row($0)) }, in: .init(place: .tab(.home), inbox: nil))
        func carried(_ id: String, _ picks: ListPicks?) -> [String] {
            Carried(own: [id], picks: picks, row: .row(id)).ids
        }
        #expect(carried("a", picks) == ["a"] && carried("a", nil) == ["a"])
        picks.toggle(.row("a"))
        picks.toggle(.row("c"))
        #expect(carried("a", picks) == ["a", "c"] && carried("c", picks) == ["a", "c"])
        #expect(carried("b", picks) == ["b"], "one that isn't picked goes alone")
    }

    // MARK: How many

    @Test func theBarCounts() {
        #expect(
            PicksBar.words(1, compact: false) == "1 selected"
                && PicksBar.words(2_140, compact: false) == "2140 selected")
        #expect(PicksBar.words(14, compact: true) == "14" && PicksBar.words(999, compact: true) == "999")
        #expect(PicksBar.words(1_000, compact: true) == "1K" && PicksBar.words(2_140, compact: true) == "2.1K")
    }
}

extension PickPressTests {
    /// A row as every list has one: its press is a stored value that reads its list from the environment.
    private struct Row: View {
        let open: () -> Void
        private let press = PressesRow()

        init(open: @escaping () -> Void) { self.open = open }

        var body: some View {
            Button {
                press(open)
            } label: {
                Color.gray
            }
            .buttonStyle(.plain)
        }
    }

    @MainActor
    private final class Hand {
        var keys: EventModifiers = []
        var opened: [String] = []
    }

    @Test func aClickedRowGoesByTheKeysHeldAndItsList() async throws {
        let (picks, cursor, hand) = (ListPicks(), ListCursor(), Hand())
        let names = ["a", "b", "c", "d"]
        picks.show(names.map { .init($0, id: .row($0)) }, in: .init(place: .tab(.home), inbox: nil))
        cursor.show(picks.rows, in: .init(place: .tab(.home), inbox: nil))
        let window = ClickedWindow(
            VStack(spacing: 0) {
                ForEach(names, id: \.self) { name in
                    Row { hand.opened.append(name) }
                        .frame(height: 50)
                        .chosenGround(.row(name), reaches: 0)
                }
                // On no list: it opens, whatever is held.
                Row { hand.opened.append("alone") }
                    .frame(height: 50)
                    .environment(\.listPicks, nil)
            }
            .environment(\.listPicks, picks)
            .environment(\.listCursor, cursor)
            .environment(\.heldKeys, HeldKeys(now: { hand.keys })), width: 200, height: 250)
        defer { window.close() }
        func click(_ index: Int, holding keys: EventModifiers = []) throws {
            hand.keys = keys
            try window.click(100, CGFloat(index) * 50 + 25)
        }

        try click(0)
        try await waitUntil("the first opens") { hand.opened == ["a"] }
        #expect(!picks.isPicking)
        try click(1, holding: .command)
        try await waitUntil("the second is picked") { picks.ids == ["b"] }
        try click(3, holding: .shift)
        try await waitUntil("every row up to the fourth is") { picks.ids == ["b", "c", "d"] }
        try click(2, holding: .command)
        try await waitUntil("the third is let go") { picks.ids == ["b", "d"] }
        // Without a key held a click still opens.
        try click(1)
        try await waitUntil("the second opens") { hand.opened == ["a", "b"] }
        try click(4, holding: .command)
        try await waitUntil("the lone one opens") { hand.opened == ["a", "b", "alone"] }
        #expect(picks.ids == ["b", "d"])
        // With none picked yet, ⇧ goes from the row the keys are on.
        picks.clear()
        #expect(cursor.move(1))
        try click(2, holding: .shift)
        try await waitUntil("every row from the first is") { picks.ids == ["a", "b", "c"] }
    }

    /// The sender's picture picks its row, and the rest of the row opens it.
    @Test func aClickOnThePictureOfARowPicksIt() async throws {
        let store = try await MailStore.sample(.bundled)
        let thread = try #require(store.lists.thread(id: "thr_1"))
        let (picks, cursor, hand) = (ListPicks(), ListCursor(), Hand())
        picks.show(
            ["thr_0", "thr_2", "thr_1"].map { .init($0, id: .row($0)) }, in: .init(place: .tab(.home), inbox: nil))
        cursor.show(picks.rows, in: .init(place: .tab(.home), inbox: nil))
        picks.toggle(.row("thr_0"))
        let window = ClickedWindow(
            HomeItem(thread: thread, inbox: store.lists.inbox(id: thread.inboxId)) { hand.opened.append("thr_1") }
                .chosenGround(.row("thr_1"))
                .padding(20)
                .frame(maxHeight: .infinity, alignment: .top)
                .environment(\.listPicks, picks)
                .environment(\.listCursor, cursor)
                .environment(\.heldKeys, HeldKeys(now: { hand.keys }))
                .environment(store), width: 400, height: 120)
        defer { window.close() }
        try window.click(28, 28)
        try await waitUntil("it is picked") { picks.ids == ["thr_0", "thr_1"] }
        try window.click(28, 28)
        try await waitUntil("it is let go") { picks.ids == ["thr_0"] }
        #expect(hand.opened.isEmpty)
        try window.click(200, 28)
        try await waitUntil("it opens") { hand.opened == ["thr_1"] }
        // With ⇧, every row from the last one picked; with none, from the row the keys are on.
        picks.clear()
        picks.toggle(.row("thr_2"))
        hand.keys = .shift
        try window.click(28, 28)
        try await waitUntil("both are picked") { picks.ids == ["thr_2", "thr_1"] }
        picks.clear()
        #expect(cursor.move(1))
        try window.click(28, 28)
        try await waitUntil("all are") { picks.isAll }
    }
}
