import SwiftUI
import Testing
import UsualMailKit

@testable import UsualMailUI

/// The open rail in a window that has no room for it, where it lies over the card: each button widens from where it
/// stands. Its glass once took the narrow rail's width and centred the wide button on it, its icon and the start of its
/// name past the window's edge.
@MainActor
struct OpenRailTests {
    @MainActor private final class Found { var frames: [CGRect] = [] }

    @Test(arguments: [DynamicTypeSize.large, .accessibility3])
    func itsButtonsWidenFromWhereTheyStand(size: DynamicTypeSize) async throws {
        let store = try await MailStore.sample()
        let drag = MailDragState(dropBeat: .seconds(60), watchEvery: .seconds(60), mouse: FakeMouse().read)
        let (found, room, inWindow) = (Found(), CGFloat(40), CGSize(width: 820, height: 560))
        let rail = Rail(
            place: .tab(.home), mark: ProfileMark(profile: nil, active: true), inboxes: store.lists.inboxes,
            counts: store.counts, drafts: 3, room: room, window: inWindow, chooseProfile: { _ in }, press: { _ in }
        )
        .environment(store)
        .environment(drag)
        .frame(width: room, alignment: .leading)
        // Where To reply, Pinned, Snoozed and Drafts are, as they tell the rail for their badges.
        .overlayPreferenceValue(RailBadgeSpot.Key.self) { spots in
            GeometryReader { proxy in
                Color.clear.onChange(of: spots.map { proxy[$0.bounds] }, initial: true) { found.frames = $1 }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .dynamicTypeSize(size)
        let window = ClickedWindow(rail, width: inWindow.width, height: inWindow.height)
        defer { window.close() }

        try await waitUntil("the rail is drawn") { found.frames.count == Rail.lists.count }
        #expect(found.frames.allSatisfy { $0.minX == 0 && $0.width == RailFit.button })
        // Mail dragged over it opens it.
        drag.over(.pinned)
        defer { drag.ended() }
        let open = RailFit.openWidth(at: size)
        try await waitUntil("its buttons are as wide as their names") { found.frames.allSatisfy { $0.width == open } }
        #expect(open > room && found.frames.allSatisfy { $0.minX == 0 })
    }
}
