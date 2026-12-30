import SwiftUI
import Testing

@testable import UsualMailUI

@Suite("Room for a finger")
struct TouchRoomTests {
    private func room(_ width: CGFloat, _ height: CGFloat, most: CGFloat = TouchRoom.side / 2) -> CGRect {
        TouchRoom(most: most).path(in: CGRect(x: 100, y: 100, width: width, height: height)).boundingRect
    }

    @Test("A small control takes presses 44 points each way, evenly around it")
    func small() {
        #expect(room(24, 24) == CGRect(x: 90, y: 90, width: 44, height: 44))
        #expect(room(80, 26) == CGRect(x: 100, y: 91, width: 80, height: 44))
    }

    @Test("One that is large enough keeps its own frame")
    func large() {
        #expect(room(120, 44) == CGRect(x: 100, y: 100, width: 120, height: 44))
        #expect(room(120, 60) == CGRect(x: 100, y: 100, width: 120, height: 60))
    }

    @Test("It ends before what stands beside it")
    func limited() {
        #expect(room(10, 10, most: 14) == CGRect(x: 86, y: 86, width: 38, height: 38))
        #expect(room(32, 32, most: 4) == CGRect(x: 96, y: 96, width: 40, height: 40))
    }
}
