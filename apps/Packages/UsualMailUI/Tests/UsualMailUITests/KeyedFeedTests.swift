import SwiftUI
import Testing
import UsualMailKit

@testable import UsualMailUI

#if os(macOS)
    /// The keys in the Feed, whose posts are as long as their mails: they go from post to post, and a mail opened from it
    /// and closed again leaves it where it was.
    extension KeyedWindowTests {
        /// Which post the Feed itself has at its top, whatever the keys last asked for.
        private func top(_ window: Window) -> String? {
            window.cursor.scrolledByHand()
            return window.cursor.target?.mail
        }

        /// The Feed slips from `post` as its posts are laid out: by code, which SwiftUI undoes at once now and then.
        private func slip(_ window: Window, from post: String, to y: CGFloat = 0) async throws {
            try await waitUntil("the Feed has slipped from \(post)") {
                try? window.scrollByCode(to: y)
                return !window.feedSeen.isAtRest(post)
            }
        }

        @Test func inTheFeedTheKeysGoFromPostToPost() async throws {
            let window = try await Window(FeedViewSeenTests.longFeed())
            defer { window.close() }
            try await window.show(.tab(.reads))
            try await window.settle()
            #expect(window.cursor.rows.count == 10 && window.cursor.chosen == nil)
            #expect(top(window) == "long_0")
            try await window.type("j")
            try await window.settle()
            #expect(top(window) == "long_1" && window.cursor.chosen == nil)
            // Back at the first, the feed stands as it opened, its margin above the post.
            try await window.type("k")
            try await window.settle()
            #expect(top(window) == "long_0" && abs(window.list?.contentView.bounds.origin.y ?? 99) < 1)
            try await window.type("j")
            try await window.settle()
            for _ in 0..<3 { try await window.type("j", every: .milliseconds(120)) }
            try await window.settle(.seconds(1))
            #expect(top(window) == "long_4")
            // A page on, in the same long post; then back to its start, and to the one before.
            try await window.press(" ")
            #expect(top(window) == "long_4")
            try await window.type("k")
            try await window.settle()
            #expect(top(window) == "long_3")
            // Archived, the next comes up in its place.
            try await window.type("e")
            try await window.settle(.seconds(1))
            #expect(window.cursor.rows.count == 9)
            #expect(top(window) == "long_4")
            // Those they stayed on before going on are read, as by hand.
            try await waitUntil("they are read") {
                ["long_0", "long_1"].allSatisfy { window.store.lists.thread(id: $0)?.unread == false }
            }
        }

        /// A letter is about the post they see, however they came to it.
        @Test func inTheFeedALetterIsAboutThePostAtTheTop() async throws {
            let window = try await Window(FeedViewSeenTests.longFeed())
            defer { window.close() }
            try await window.show(.tab(.reads))
            try await window.type("jj")
            try await window.settle()
            #expect(window.cursor.target?.mail == "long_2")
            // On by hand.
            try await window.scrollByHand(pages: 6)
            let there = try #require(window.cursor.target?.mail)
            #expect(there > "long_2")
            // Through the open mails, and back at the last of them.
            try await window.type("ojj")
            let last = try #require(window.nav.reading)
            #expect(last > there)
            try await window.type("u")
            try await waitUntil("the Feed is back at it") { top(window) == last && window.feedSeen.isAtRest(last) }
            // And stays there as the posts, built anew, find their heights.
            try await window.settle(.seconds(1))
            #expect(top(window) == last && window.feedSeen.isAtRest(last))
        }

        /// Opened with the mouse and closed again, soon or late, a post is where they were: its header at the top.
        @Test(arguments: [Duration.milliseconds(60), .milliseconds(1200)])
        func theFeedComesBackAtThePostTheyOpened(after: Duration) async throws {
            let window = try await Window(FeedViewSeenTests.longFeed())
            defer { window.close() }
            try await window.show(.tab(.reads))
            for pages in [3, 2, 2] {
                try await window.scrollByHand(pages: pages)
                let post = try #require(top(window))
                #expect(post != "long_0")
                window.nav.open(post)
                try await window.settle(after)
                window.nav.back()
                try await window.settle()
                try await waitUntil("the Feed is back at \(post)") {
                    top(window) == post && window.feedSeen.isAtRest(post)
                }
            }
        }

        /// Not at the post it was left at, the Feed goes there by itself as a mail is closed, and goes there again
        /// while its posts, built anew, still move it; until the person goes on, by a key or to the top.
        @Test func theFeedIsHeldAtItsPostUntilThePersonGoesOn() async throws {
            let window = try await Window(FeedViewSeenTests.longFeed())
            defer { window.close() }
            let seen = window.feedSeen
            try await window.show(.tab(.reads))
            try await window.scrollByHand(pages: 3)
            let post = try #require(top(window))
            #expect(post != "long_0")
            // A mail opened and closed over a feed that stays there and has slipped meanwhile, all its posts laid out.
            seen.mailOpened()
            try await slip(window, from: post)
            try await window.settle(.seconds(2))
            #expect(!seen.isAtRest(post))
            seen.mailClosed()
            try await waitUntil("the Feed is back at \(post)") { seen.isAtRest(post) }
            // Moved once more, long after.
            try await window.settle(.seconds(2))
            try await slip(window, from: post)
            try await waitUntil("the Feed is there again") { seen.isAtRest(post) }
            let index = try #require(window.cursor.rows.firstIndex { $0.mail == post })
            try await window.type("j")
            let next = try #require(window.cursor.rows[index + 1].mail)
            try await waitUntil("the key goes on to the next, \(next)") { top(window) == next && seen.isAtRest(next) }
            try await window.settle(.seconds(1))
            #expect(seen.isAtRest(next))
            seen.mailOpened()
            seen.mailClosed()
            try await window.settle()
            seen.newShowing()
            try await window.settle(.seconds(2))
            #expect(abs(window.list?.contentView.bounds.origin.y ?? 99) < 1)
        }

        /// The posts a key comes past are laid out only then, and may move the one it goes to: it is held there too, until
        /// their own scroll.
        @Test func thePostAKeyGoesToIsHeldUntilTheyScroll() async throws {
            let window = try await Window(FeedViewSeenTests.longFeed())
            defer { window.close() }
            let seen = window.feedSeen
            try await window.show(.tab(.reads))
            try await window.type("jjj", every: .milliseconds(120))
            try await waitUntil("the keys are at long_3") { seen.isAtRest("long_3") }
            // The key's own scroll over, all posts laid out.
            try await window.settle(.seconds(2))
            for y in [0, 6_000] {
                try await slip(window, from: "long_3", to: CGFloat(y))
                try await waitUntil("it is there again") { seen.isAtRest("long_3") }
            }
            try await window.scrollByHand(pages: 1)
            try await slip(window, from: "long_3")
            try await window.settle(.seconds(1))
            #expect(!seen.isAtRest("long_3"))
        }

        /// What a Feed still tells while a mail takes its place doesn't change where it was left.
        @Test func aMailInItsPlaceLeavesTheFeedsPostAlone() async throws {
            let window = try await Window(FeedViewSeenTests.longFeed())
            defer { window.close() }
            try await window.show(.tab(.reads))
            try await window.scrollByHand(pages: 3)
            let post = try #require(top(window))
            window.nav.open(post)
            try await window.settle()
            window.feedSeen.scrolling(true)
            window.feedSeen.place("long_9", FeedSeen.Frame(top: 100, end: 1_600, ready: true))
            #expect(window.feedSeen.leftAt == post)
        }

        /// By a pull, its button or the tab, the Feed goes to its top; a letter must not find the post a key was on.
        @Test func shownAfreshTheFeedHasNoPostOfAKeysBefore() async throws {
            let window = try await Window(FeedViewSeenTests.longFeed())
            defer { window.close() }
            try await window.show(.tab(.reads))
            // Past two posts too fast to have read them, so they are still new, and above it.
            try await window.type("jjj", every: .milliseconds(100))
            #expect(window.cursor.target?.mail == "long_3")
            window.feedSeen.newShowing()
            try await window.settle(.seconds(1))
            let first = try #require(window.cursor.rows.first?.mail)
            #expect(first != "long_3" && window.cursor.target?.mail == first)
        }

        @Test func aPageDownInTheFeedIsThePersonsScroll() async throws {
            let window = try await Window(FeedViewSeenTests.longFeed())
            defer { window.close() }
            try await window.show(.tab(.reads))
            // On screen a moment, then left by the top.
            try await window.settle(.seconds(1))
            for _ in 0..<4 { try await window.press(" ", every: .milliseconds(400)) }
            try await waitUntil("the first is read") { window.store.lists.thread(id: "long_0")?.unread == false }
            #expect(window.store.lists.thread(id: "long_5")?.unread == true)
        }
    }
#endif
