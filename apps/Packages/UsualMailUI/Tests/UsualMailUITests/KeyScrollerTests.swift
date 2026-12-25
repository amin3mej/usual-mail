import SwiftUI
import Testing

@testable import UsualMailUI

#if os(macOS)
    import AppKit

    /// The keys that move what is on the card (`KeyScroller`), on each kind of page the card shows, in offscreen windows.
    @MainActor
    @Suite(.serialized)
    struct KeyScrollerTests {
        /// A page of the card's, hosted.
        @MainActor
        private final class Page {
            let window: NSWindow
            let host: NSHostingView<AnyView>
            let scroller = KeyScroller()

            init(_ view: some View) {
                let frame = CGRect(x: -4_000, y: -4_000, width: 500, height: 600)
                window = NSWindow(contentRect: frame, styleMask: [.borderless], backing: .buffered, defer: false)
                window.isReleasedWhenClosed = false
                host = NSHostingView(rootView: AnyView(view))
                host.frame = CGRect(origin: .zero, size: frame.size)
                window.contentView = host
                window.orderFrontRegardless()
                host.layoutSubtreeIfNeeded()
            }

            var scroll: NSScrollView? { Self.scrolls(host).first }

            /// How far down the page is.
            var y: CGFloat { (scroll?.contentView.bounds.origin.y ?? -1) + (scroll?.contentInsets.top ?? 0) }

            func press(_ how: KeyScroll) async throws -> Bool {
                let moved = scroller.scroll(how, in: window)
                try await stands()
                return moved
            }

            /// Waits until nothing has moved it for a while: on a busy Mac it is on its way for longer.
            func stands() async throws {
                var (last, still) = (y, 0)
                for _ in 0..<200 where still < 9 {
                    try await Task.sleep(for: .milliseconds(50))
                    still = y == last ? still + 1 : 0
                    last = y
                }
            }

            static func scrolls(_ view: NSView) -> [NSScrollView] {
                view.subviews.reduce(into: (view as? NSScrollView).map { [$0] } ?? []) { $0 += scrolls($1) }
            }
        }

        private static var lines: some View {
            ForEach(0..<100, id: \.self) { Text("Line \($0)").frame(height: 20) }
        }

        private func check(_ page: Page) async throws {
            defer { page.window.close() }
            try await Task.sleep(for: .milliseconds(200))
            #expect(page.y == 0)
            #expect(try await page.press(.page(down: false)) == false, "already at the top")
            #expect(try await page.press(.page(down: true)))
            let down = page.y
            #expect(down > 400 && down < 600, "a page less a little of what was read: \(down)")
            #expect(try await page.press(.lines(down: true)))
            #expect(abs(page.y - down - KeyScroller.lines) < 2)
            #expect(try await page.press(.page(down: false)))
            #expect(abs(page.y - KeyScroller.lines) < 2)
            #expect(try await page.press(.end(down: true)))
            #expect(page.y > 1_000, "\(page.y)")
            #expect(try await page.press(.page(down: true)) == false, "already at the end")
            #expect(try await page.press(.end(down: false)))
            #expect(abs(page.y) < 1, "\(page.y)")
        }

        @Test func aMail() async throws {
            try await check(Page(ScrollView { VStack(spacing: 0) { Self.lines } }))
        }

        @Test func aList() async throws {
            try await check(Page(ScrollView { LazyVStack(spacing: 0) { Self.lines } }))
        }

        @Test func aSettingsPage() async throws {
            try await check(Page(SettingsView.page { Self.lines }))
        }

        @Test func twoPressesGoTwoPagesAndAnotherKeyHoldsThePageStill() async throws {
            let page = Page(ScrollView { VStack(spacing: 0) { Self.lines } })
            defer { page.window.close() }
            try await Task.sleep(for: .milliseconds(200))
            #expect(page.scroller.scroll(.page(down: true), in: page.window))
            try await Task.sleep(for: .milliseconds(60))
            #expect(page.y < 552)
            #expect(try await page.press(.page(down: true)))
            #expect(abs(page.y - 1_104) < 2, "\(page.y)")
            // Held where it is, on its way.
            #expect(page.scroller.scroll(.page(down: false), in: page.window))
            try await waitUntil("it is on its way") { page.y < 1_090 }
            #expect(!page.scroller.scroll(nil, in: page.window))
            let held = page.y
            #expect(held > 552 && held < 1_104, "\(held)")
            // From there, not from where it was going, a press right after it goes a page.
            #expect(page.scroller.scroll(.lines(down: true), in: page.window))
            try await page.stands()
            #expect(abs(page.y - (held + KeyScroller.lines)) < 2, "\(page.y)")
            #expect(!page.scroller.scroll(nil, in: page.window))
            try await Task.sleep(for: .milliseconds(200))
            #expect(abs(page.y - (held + KeyScroller.lines)) < 2, "nothing was moving it: \(page.y)")
        }

        /// A lazy list only guesses how long it is, from the rows it has laid out.
        @Test func theEndIsTheLastRowsHoweverHighTheyAre() async throws {
            final class Sight { var last = false }
            let sight = Sight()
            let page = Page(
                ScrollView {
                    LazyVStack(spacing: 0) {
                        ForEach(0..<300, id: \.self) { row in
                            Text("Row \(row)").frame(height: row < 60 ? 20 : 110)
                                .onScrollVisibilityChange(threshold: 0.9) { if row == 299 { sight.last = $0 } }
                        }
                    }
                })
            defer { page.window.close() }
            try await Task.sleep(for: .milliseconds(200))
            #expect(page.scroller.scroll(.end(down: true), in: page.window))
            // Pressed again on the way, it is on the way already: no beep.
            #expect(page.scroller.scroll(.end(down: true), in: page.window))
            let end = CGFloat(60 * 20 + 240 * 110 - 600)
            for _ in 0..<100 where abs(page.y - end) > 1 { try await Task.sleep(for: .milliseconds(50)) }
            // On a very busy Mac the list may go on taking itself for shorter than it is, its last row at its end.
            let known = (page.scroll?.documentView?.frame.height ?? 0) - 600
            #expect(abs(page.y - known) <= 1 && sight.last, "\(page.y) of \(known)")
            try await Task.sleep(for: .milliseconds(700))
            #expect(!page.scroller.scroll(.end(down: true), in: page.window), "there")
        }

        @MainActor
        @Observable
        final class Growing {
            var rows = 100
        }

        private struct GrowingPage: View {
            let growing: Growing
            var body: some View {
                ScrollView {
                    VStack(spacing: 0) {
                        ForEach(0..<growing.rows, id: \.self) { Text("Line \($0)").frame(height: 20) }
                    }
                }
            }
        }

        /// On a busy Mac a list says how long it is only after the key has got to the end it knew.
        @Test func aListLongerThanItSaidIsFollowed() async throws {
            let growing = Growing()
            let page = Page(GrowingPage(growing: growing))
            defer { page.window.close() }
            try await Task.sleep(for: .milliseconds(200))
            #expect(page.scroller.scroll(.end(down: true), in: page.window))
            for _ in 0..<500 where page.y < 1_399 { try await Task.sleep(for: .milliseconds(2)) }
            try await Task.sleep(for: .milliseconds(100))
            growing.rows = 200
            for _ in 0..<100 where page.y < 3_399 { try await Task.sleep(for: .milliseconds(20)) }
            #expect(abs(page.y - 3_400) < 2, "\(page.y)")
        }

        /// It looks a few times whether the list has grown; a hand that scrolls meanwhile (`KeyWatch`) has the page.
        @Test func aHandAtTheEndIsNotPulledBack() async throws {
            let page = Page(ScrollView { VStack(spacing: 0) { Self.lines } })
            defer { page.window.close() }
            try await Task.sleep(for: .milliseconds(200))
            #expect(page.scroller.scroll(.end(down: true), in: page.window))
            for _ in 0..<500 where page.y < 1_399 { try await Task.sleep(for: .milliseconds(2)) }
            #expect(page.y >= 1_399)
            #expect(!page.scroller.scroll(nil, in: page.window))
            page.scroll?.pageUp(nil)
            try await Task.sleep(for: .milliseconds(600))
            #expect(page.y < 1_000, "\(page.y)")
        }

        /// The end of an earlier press's way is not the end of the last one's.
        @Test func threePressesGoThreePages() async throws {
            let page = Page(ScrollView { VStack(spacing: 0) { ForEach(0..<2, id: \.self) { _ in Self.lines } } })
            defer { page.window.close() }
            try await Task.sleep(for: .milliseconds(200))
            // The third after the first has got there, and before the second has.
            for _ in 0..<2 {
                #expect(page.scroller.scroll(.page(down: true), in: page.window))
                try await Task.sleep(for: .milliseconds(130))
            }
            #expect(try await page.press(.page(down: true)))
            #expect(abs(page.y - 3 * (600 - 48)) < 2, "\(page.y)")
        }

        /// The card's own bar lies over the top of a page, and a sheet's foot over the bottom of one.
        @Test func aPageUnderABarGoesByWhatIsLeftOfIt() async throws {
            let view = ScrollView { VStack(spacing: 0) { Self.lines } }
                .safeAreaInset(edge: .top, spacing: 0) { Color.clear.frame(height: 100) }
                .safeAreaInset(edge: .bottom, spacing: 0) { Color.clear.frame(height: 60) }
            let page = Page(view)
            defer { page.window.close() }
            try await Task.sleep(for: .milliseconds(200))
            #expect(page.scroll?.contentInsets.top == 100 && page.y == 0)
            #expect(try await page.press(.page(down: true)))
            #expect(abs(page.y - (440 - 48)) < 2, "\(page.y)")
            #expect(try await page.press(.end(down: true)))
            #expect(abs(page.y - (2_000 - 440)) < 2, "\(page.y)")
            #expect(try await page.press(.end(down: false)))
            #expect(abs(page.y) < 1, "\(page.y)")
        }

        /// A quoted table in a mail, a list of files: the page itself moves. One that fits its place has nowhere to go.
        @Test func theLargestThatHasMoreToShowMoves() async throws {
            let long = ScrollView { VStack(spacing: 0) { Self.lines }.frame(maxWidth: .infinity) }
            let view = VStack(spacing: 0) {
                ScrollView { Text("All of it").frame(maxWidth: .infinity, minHeight: 40) }.frame(height: 400)
                HStack(spacing: 0) {
                    long.frame(width: 120)
                    long
                }
            }
            let page = Page(view)
            defer { page.window.close() }
            try await Task.sleep(for: .milliseconds(200))
            #expect(try await page.press(.lines(down: true)))
            let moved = Page.scrolls(page.host).filter { $0.contentView.bounds.origin.y > 1 }
            #expect(moved.map(\.frame.width) == [380])
        }

        /// What SwiftUI says of a list's scrolls.
        @MainActor
        private final class Phases {
            var seen: [ScrollPhase] = []
        }

        /// SwiftUI takes it for the person's own scroll, which it is: a scroll of its own under way gives way to it.
        @Test func swiftUISaysItIsThePersonsScroll() async throws {
            let phases = Phases()
            let proxies = Proxies()
            let list = ScrollViewReader { proxy in
                ScrollView { LazyVStack(spacing: 0) { Self.lines } }
                    .onScrollPhaseChange { phases.seen.append($1) }
                    .onAppear { proxies.last = proxy }
            }
            let page = Page(list)
            defer { page.window.close() }
            try await Task.sleep(for: .milliseconds(200))
            phases.seen = []
            #expect(try await page.press(.page(down: true)))
            #expect(phases.seen == [.interacting, .idle])
            let down = page.y
            withAnimation(.linear(duration: 0.6)) { proxies.last?.scrollTo(0, anchor: .top) }
            try await Task.sleep(for: .milliseconds(100))
            #expect(page.y < down)
            #expect(try await page.press(.end(down: true)))
            try await Task.sleep(for: .milliseconds(400))
            #expect(page.y > 1_000, "it stays there: \(page.y)")
            #expect(try await page.press(.end(down: true)) == false)
        }

        @MainActor
        private final class Proxies {
            var last: ScrollViewProxy?
        }
    }
#endif
