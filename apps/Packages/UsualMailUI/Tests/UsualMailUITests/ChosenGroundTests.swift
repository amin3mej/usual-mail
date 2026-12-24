import SwiftUI
import Testing

@testable import UsualMailUI

/// The ground of the row the keys are on and of the picked ones (`chosenGround`), drawn offscreen.
@MainActor
struct ChosenGroundTests {
    /// How dark the ground is beside the row, 0 where it is white: the row itself is white too.
    private func shade(_ cursor: ListCursor?, picks: ListPicks? = nil, keys: Bool = true) throws -> Double {
        let row = Color.white.frame(width: 100, height: 40)
            .chosenGround(.row("b"), keys: keys)
            .environment(\.listCursor, cursor)
            .environment(\.listPicks, picks)
            .padding(20)
            .background(.white)
        let beside = CGRect(x: 14, y: 30, width: 4, height: 10)
        let pixels = try Picture(of: row).pixels(in: beside)
        return 255 - pixels.map(\.luma).reduce(0, +) / Double(pixels.count)
    }

    @Test func onlyTheChosenRowHasOne() throws {
        let cursor = ListCursor()
        cursor.show([.init("a", id: .row("a")), .init("b", id: .row("b"))], in: .init(place: .tab(.home), inbox: nil))
        #expect(try shade(nil) < 1)
        #expect(try shade(cursor) < 1)
        _ = cursor.move(1)
        #expect(try shade(cursor) < 1, "the one before it is")
        _ = cursor.move(1)
        #expect(try shade(cursor) > 8)
        #expect(try shade(cursor, keys: false) < 1, "search marks its own")
        #expect(cursor.hide())
        #expect(try shade(cursor) < 1)
    }

    @Test func aPickedRowHasOneAndTheChosenOneStandsOutAmongThem() throws {
        let (cursor, picks) = (ListCursor(), ListPicks())
        let rows: [ListCursor.Row] = [.init("a", id: .row("a")), .init("b", id: .row("b"))]
        let list = ScrollPlaces.Key(place: .tab(.home), inbox: nil)
        cursor.show(rows, in: list)
        picks.show(rows, in: list)
        picks.toggle(.row("a"))
        #expect(try shade(cursor, picks: picks) < 1)
        picks.toggle(.row("b"))
        let picked = try shade(cursor, picks: picks)
        #expect(picked > 6)
        #expect(cursor.move(1) && cursor.move(1))
        #expect(try shade(cursor, picks: picks) > picked + 8)
    }
}
