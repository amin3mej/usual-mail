#if os(macOS)
    import AppKit

    /// Moves what is on the card by key: the open mail, a list, a page of Settings. SwiftUI is told that a person's
    /// scroll begins and ends, as it is of a wheel's and a trackpad's, and says so in the scroll's phase
    /// (`ScrollPhase.interacting`).
    @MainActor
    final class KeyScroller {
        /// How far an arrow goes in a mail.
        static let lines: CGFloat = 60

        /// A key's scroll under way.
        private struct Way {
            let view: NSScrollView
            let y: CGFloat
            let turn: Int
            /// It got to the list's end, and only sees whether that is the end.
            var there = false
        }

        private var way: Way?
        private var turn = 0

        /// False when there is nothing to move, or it is at that end. Nil: a scroll under way stays where it is now, for
        /// a key that goes by what the person sees, and for their hand.
        func scroll(_ how: KeyScroll?, in window: NSWindow) -> Bool {
            guard let how else {
                stop()
                return false
            }
            guard let view = window.contentView.flatMap(Self.largest) else { return false }
            let going = way.flatMap { $0.view === view ? $0 : nil }
            // From where the last press ends, so two of them go two pages.
            guard let y = Self.goal(how, from: going?.y ?? view.contentView.bounds.origin.y, in: view) else {
                return going?.there == false
            }
            if going == nil {
                stop()
                NotificationCenter.default.post(name: NSScrollView.willStartLiveScrollNotification, object: view)
                // A scroll of SwiftUI's own under way ends here, instead of pulling the page back later.
                view.contentView.scroll(to: view.contentView.bounds.origin)
            }
            go(to: y, how, in: view)
            return true
        }

        /// Where `how` leads from `y`; nil when it is there already.
        private static func goal(_ how: KeyScroll, from y: CGFloat, in view: NSScrollView) -> CGFloat? {
            guard let document = view.documentView else { return nil }
            let (room, insets) = (view.contentView.bounds.height, view.contentInsets)
            let (top, end) = (-insets.top, document.frame.height - room + insets.bottom)
            let page = room - insets.top - insets.bottom
            let wanted: CGFloat =
                switch how {
                // A little of what was read stays, to go on from.
                case .page(let down): y + (down ? 1 : -1) * max(page - 48, page / 2)
                case .lines(let down): y + (down ? 1 : -1) * lines
                case .end(let down): down ? end : top
                }
            let goal = min(max(wanted, top), max(end, top))
            return abs(goal - y) >= 1 ? goal : nil
        }

        private func go(to y: CGFloat, _ how: KeyScroll, in view: NSScrollView, again: Int = 10) {
            turn += 1
            let turn = turn
            way = Way(view: view, y: y, turn: turn)
            let clip = view.contentView
            NSAnimationContext.runAnimationGroup { context in
                context.duration = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion ? 0 : how.duration
                context.timingFunction = CAMediaTimingFunction(name: .easeOut)
                clip.animator().setBoundsOrigin(NSPoint(x: clip.bounds.origin.x, y: y))
                view.reflectScrolledClipView(clip)
            } completionHandler: { [weak self] in
                MainActor.assumeIsolated { self?.arrived(turn, how, again: again) }
            }
        }

        /// A lazy list only guesses how long it is, and knows better a moment after its last rows are there: the end is
        /// where it still is after a few `looks`.
        private func arrived(_ turn: Int, _ how: KeyScroll, again: Int, looks: Int = 10) {
            // Another key took over.
            guard let way, way.turn == turn else { return }
            guard case .end = how, again > 0, looks > 0 else { return ended() }
            let y = way.view.contentView.bounds.origin.y
            if let end = Self.goal(how, from: y, in: way.view) {
                return go(to: end, how, in: way.view, again: again - 1)
            }
            self.way = Way(view: way.view, y: y, turn: turn, there: true)
            Task { [weak self] in
                try? await Task.sleep(for: .milliseconds(60))
                self?.arrived(turn, how, again: again, looks: looks - 1)
            }
        }

        private func stop() {
            guard let way else { return }
            let clip = way.view.contentView
            NSAnimationContext.runAnimationGroup { context in
                context.duration = 0
                clip.animator().setBoundsOrigin(clip.bounds.origin)
            }
            ended()
        }

        private func ended() {
            guard let way else { return }
            self.way = nil
            NotificationCenter.default.post(name: NSScrollView.didEndLiveScrollNotification, object: way.view)
        }

        /// The largest scroll view in sight that has more to show than fits.
        private static func largest(in view: NSView) -> NSScrollView? {
            scrollViews(in: view)
                .filter {
                    !$0.isHiddenOrHasHiddenAncestor
                        && ($0.documentView?.frame.height ?? 0) > $0.contentView.bounds.height + 1
                }
                .max { area($0) < area($1) }
        }

        private static func scrollViews(in view: NSView) -> [NSScrollView] {
            view.subviews.reduce(into: (view as? NSScrollView).map { [$0] } ?? []) { $0 += scrollViews(in: $1) }
        }

        private static func area(_ view: NSScrollView) -> CGFloat {
            view.visibleRect.width * view.visibleRect.height
        }
    }

    extension KeyScroll {
        fileprivate var duration: Double {
            switch self {
            case .lines: 0.1
            case .page, .end: 0.22
            }
        }
    }
#endif
