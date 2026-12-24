import SwiftUI
import Testing

@testable import UsualMailUI

/// The mark around the row the keys are on (`chosenGround`), drawn offscreen.
@MainActor
struct ChosenGroundTests {
    /// How dark the ground is beside the row, 0 where it is white: the row itself is white too.
    private func shade(_ cursor: ListCursor?) throws -> Double {
        let row = Color.white.frame(width: 100, height: 40)
            .chosenGround(.row("b"))
            .environment(\.listCursor, cursor)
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
        #expect(cursor.hide())
        #expect(try shade(cursor) < 1)
    }
}
