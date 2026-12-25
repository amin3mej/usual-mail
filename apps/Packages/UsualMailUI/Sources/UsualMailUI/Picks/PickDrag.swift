import SwiftUI

extension View {
    /// For the lazy stack of a list whose rows can be picked: on the iPhone, pressing a row's picture and dragging
    /// picks every row the finger passes, the list scrolling on under it at its top and foot. Each row says where it is
    /// (`placedForPicking`).
    func picksByDragging() -> some View {
        #if os(iOS)
            modifier(PicksByDragging())
        #else
            self
        #endif
    }

    /// Where a row is in its list, for the finger (`picksByDragging`).
    func placedForPicking(_ row: ListRowID) -> some View {
        #if os(iOS)
            modifier(PlacedRow(row: row))
        #else
            self
        #endif
    }
}

/// How a press on a picture and a drag from it pick rows, in the list's own coordinates (`space`), which scroll with
/// it.
enum PickDrag {
    static let space = "picks"
    /// How long a press lasts before it picks. Shorter is a tap, which picks too, or the start of a scroll.
    static let hold: TimeInterval = 0.2
    /// How near the top or the foot of what shows the finger is when the list scrolls on.
    static let edge: CGFloat = 72

    /// How far from the list's leading edge a press still counts as on a picture `side` points wide.
    static func across(side: CGFloat) -> CGFloat { Theme.pageInset + side + 6 }

    /// The row whose picture, `side` points high, is at `point`.
    static func picture(at point: CGPoint, side: CGFloat, in frames: [ListRowID: CGRect]) -> ListRowID? {
        guard point.x <= across(side: side) else { return nil }
        return frames.first { (-10...side + 18).contains(point.y - $0.value.minY) }?.key
    }

    /// The row at `y`, or the nearest to it.
    static func row(at y: CGFloat, in frames: [ListRowID: CGRect]) -> ListRowID? {
        frames.min { distance($0.value, y) < distance($1.value, y) }?.key
    }

    private static func distance(_ frame: CGRect, _ y: CGFloat) -> CGFloat {
        max(frame.minY - y, y - frame.maxY, 0)
    }

    /// How fast the list scrolls with the finger at `y` of what shows, from `top` to `foot`: points a second, faster
    /// the nearer the end, up being less than nothing.
    static func speed(at y: CGFloat, from top: CGFloat, to foot: CGFloat) -> CGFloat {
        let fastest: CGFloat = 900
        if y < top + edge { return -fastest * min(1, (top + edge - y) / edge) }
        if y > foot - edge { return fastest * min(1, (y - foot + edge) / edge) }
        return 0
    }
}

/// Where one row is in its list.
@MainActor
final class RowPlace {
    var frame: CGRect?
}

/// One view whether there are picks or not, as `PickAction` is.
struct PlacedRow: ViewModifier {
    let row: ListRowID
    @Environment(\.listPicks) private var picks
    /// Kept while the row is away: a lazy stack can bring one back as it was (its mail's archiving undone, say) without
    /// telling its place again.
    @State private var place = RowPlace()

    func body(content: Content) -> some View {
        content
            .onGeometryChange(for: CGRect.self) {
                $0.frame(in: .named(PickDrag.space))
            } action: {
                place.frame = $0
            }
            .onAppear { picks?.places[row] = place }
            .onDisappear {
                // Unless the row is back already, as another view.
                if picks?.places[row] === place { picks?.places[row] = nil }
            }
    }
}

#if os(iOS)
    import UIKit

    private struct PicksByDragging: ViewModifier {
        @Environment(\.listPicks) private var picks
        @Grown private var side = Avatar.side

        func body(content: Content) -> some View {
            if let picks {
                content
                    .gesture(PicturePress(picks: picks, side: side))
                    .coordinateSpace(.named(PickDrag.space))
            } else {
                content
            }
        }
    }

    /// The press on a picture, and the finger's way from there until it is lifted.
    private struct PicturePress: UIGestureRecognizerRepresentable {
        let picks: ListPicks
        /// The pictures' side.
        let side: CGFloat

        func makeCoordinator(converter: CoordinateSpaceConverter) -> Coordinator {
            Coordinator(picks: picks, side: side, converter: converter)
        }

        func makeUIGestureRecognizer(context: Context) -> UILongPressGestureRecognizer {
            let press = UILongPressGestureRecognizer()
            press.minimumPressDuration = PickDrag.hold
            press.delegate = context.coordinator
            return press
        }

        func updateUIGestureRecognizer(_ press: UILongPressGestureRecognizer, context: Context) {
            context.coordinator.side = side
        }

        func handleUIGestureRecognizerAction(_ press: UILongPressGestureRecognizer, context: Context) {
            switch press.state {
            case .began: context.coordinator.began(press)
            case .changed: context.coordinator.moved(press)
            default: context.coordinator.ended()
            }
        }

        @MainActor
        final class Coordinator: NSObject, UIGestureRecognizerDelegate {
            private let picks: ListPicks
            var side: CGFloat
            private let converter: CoordinateSpaceConverter
            private let feel = UISelectionFeedbackGenerator()
            private weak var list: UIScrollView?
            /// The finger, in its window.
            private var finger = CGPoint.zero
            private var clock: CADisplayLink?

            init(picks: ListPicks, side: CGFloat, converter: CoordinateSpaceConverter) {
                self.picks = picks
                self.side = side
                self.converter = converter
            }

            /// Anywhere but on a picture a press is the row's own, for its menu.
            func gestureRecognizer(_ press: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
                PickDrag.picture(at: inList(touch.location(in: nil)), side: side, in: picks.frames) != nil
            }

            func began(_ press: UIGestureRecognizer) {
                finger = press.location(in: nil)
                guard let row = PickDrag.picture(at: inList(finger), side: side, in: picks.frames) else { return }
                feel.prepare()
                picks.toggle(row)
                feel.selectionChanged()
                list = Self.list(under: finger, in: press.view?.window)
            }

            func moved(_ press: UIGestureRecognizer) {
                finger = press.location(in: nil)
                stretch()
                guard clock == nil, speed != 0 else { return }
                let clock = CADisplayLink(target: self, selector: #selector(scroll))
                clock.add(to: .main, forMode: .common)
                self.clock = clock
            }

            func ended() {
                clock?.invalidate()
                clock = nil
            }

            private func stretch() {
                guard let row = PickDrag.row(at: inList(finger).y, in: picks.frames), row != picks.end else { return }
                picks.stretch(to: row)
                feel.selectionChanged()
            }

            private func inList(_ point: CGPoint) -> CGPoint {
                converter.convert(globalPoint: point, to: .named(PickDrag.space))
            }

            private var speed: CGFloat {
                guard let list else { return 0 }
                let shown = list.convert(list.bounds.inset(by: list.adjustedContentInset), to: nil)
                return PickDrag.speed(at: finger.y, from: shown.minY, to: shown.maxY)
            }

            @objc private func scroll(_ clock: CADisplayLink) {
                guard let list, speed != 0 else { return ended() }
                let inset = list.adjustedContentInset
                let last = max(-inset.top, list.contentSize.height + inset.bottom - list.bounds.height)
                let y = list.contentOffset.y + speed * (clock.targetTimestamp - clock.timestamp)
                list.contentOffset.y = min(max(y, -inset.top), last)
                stretch()
            }

            private static func list(under point: CGPoint, in window: UIWindow?) -> UIScrollView? {
                var view = window?.hitTest(point, with: nil)
                while let shown = view {
                    if let list = shown as? UIScrollView { return list }
                    view = shown.superview
                }
                return nil
            }
        }
    }
#endif
