import SwiftUI

/// Where a finger's press counts for a control drawn smaller than 44 points, the least Apple asks for a touch: the
/// control's own frame, let out evenly to 44 each way, but no further than `most` on a side, so that it ends before what
/// stands beside it. Nothing moves and nothing looks larger.
struct TouchRoom: Shape {
    static let side: CGFloat = 44
    var most: CGFloat = side / 2

    func path(in rect: CGRect) -> Path {
        Path(
            rect.insetBy(
                dx: -min(most, max(0, (Self.side - rect.width) / 2)),
                dy: -min(most, max(0, (Self.side - rect.height) / 2))))
    }
}

extension View {
    /// `TouchRoom` around a button's label on the iPhone; on the Mac a pointer needs none, and the label keeps the
    /// shape it has. After any `contentShape` of the label's own, which it takes the place of.
    @ViewBuilder func touchRoom(atMost most: CGFloat = TouchRoom.side / 2) -> some View {
        #if os(iOS)
            contentShape(TouchRoom(most: most))
        #else
            self
        #endif
    }
}
