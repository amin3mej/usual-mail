import SwiftUI
import Testing
import UsualMailKit

@testable import UsualMailUI

#if os(macOS)
    import AppKit

    /// The window's pages with the keys at work on them (`KeysInWindow`, `ListRows`), hosted far off screen and driven by
    /// key events, as the Mac sends them: every list says which rows it has, the chosen one stays in sight, and what the
    /// keys do goes on from it. On the sample, whose actions stay.
    @MainActor
    @Suite(.serialized)
    struct KeyedWindowTests {
        /// What the window keeps, and what it shows.
        @MainActor
        @Observable
        fileprivate final class Window {
            var nav = Navigation()
            @ObservationIgnored let cursor = ListCursor()
            let picks = ListPicks()
            @ObservationIgnored let feedSeen = FeedSeen()
            @ObservationIgnored let search = SearchModel()
            /// The rows wholly in sight, of a list whose rows have `ListRowID`s; and the Inbox page's threads.
            @ObservationIgnored var inSight: Set<ListRowID> = []
            @ObservationIgnored var threadsInSight: Set<String> = []
            @ObservationIgnored let store: MailStore
            @ObservationIgnored private var window: NSWindow!
            @ObservationIgnored private var timestamp = ProcessInfo.processInfo.systemUptime

            init(_ data: SampleData) async throws {
                store = try await MailStore.sample(data, keepsActions: true)
                let session = AppSession(
                    credentials: MemoryCredentialStore(), databaseDirectory: nil, deviceName: "Test", listens: false)
                let frame = CGRect(x: -6_000, y: -6_000, width: 700, height: 800)
                window = NSWindow(contentRect: frame, styleMask: [.borderless], backing: .buffered, defer: false)
                window.isReleasedWhenClosed = false
                let host = NSHostingView(rootView: Stage(window: self, session: session).environment(store))
                host.frame = CGRect(origin: .zero, size: frame.size)
                window.contentView = host
                window.orderFrontRegardless()
                host.layoutSubtreeIfNeeded()
                try await settle()
            }

            func close() {
                window.contentView = nil
                window.close()
            }

            func settle(_ time: Duration = .milliseconds(450)) async throws {
                try await Task.sleep(for: time)
            }

            func show(_ place: Place) async throws {
                nav.show(place)
                try await settle()
            }

            /// Presses each letter, `every` so often.
            func type(_ letters: String, every: Duration = .milliseconds(450)) async throws {
                for letter in letters { try await press(String(letter), every: every) }
            }

            func press(_ characters: String, every: Duration = .milliseconds(450)) async throws {
                // SwiftUI and AppKit take events in the order of their times.
                timestamp += 0.01
                let event = NSEvent.keyEvent(
                    with: .keyDown, location: .zero, modifierFlags: [], timestamp: timestamp,
                    windowNumber: window.windowNumber, context: nil, characters: characters,
                    charactersIgnoringModifiers: characters, isARepeat: false, keyCode: 0)!
                NSApplication.shared.sendEvent(event)
                try await settle(every)
            }

            func press(_ key: Int) async throws {
                try await press(String(Character(Unicode.Scalar(UInt32(key))!)))
            }

            /// The list's scroll view.
            var list: NSScrollView? {
                func scrolls(_ view: NSView) -> [NSScrollView] {
                    (view as? NSScrollView).map { [$0] } ?? view.subviews.flatMap { scrolls($0) }
                }
                return window.contentView.map(scrolls)?.last { !$0.isHiddenOrHasHiddenAncestor }
            }

            /// Moves the list down by the scroll view's own Page Down, which SwiftUI takes for the person's scroll as it
            /// does a wheel's; wheel events made here reach no window on screen.
            func scrollByHand(pages: Int) async throws {
                let list = try #require(self.list)
                for _ in 0..<pages {
                    list.pageDown(nil)
                    try await settle()
                }
            }

            /// Whether the row the keys are on is wholly in sight.
            var seesChosen: Bool {
                guard let row = cursor.target else { return false }
                return inSight.contains(row.id) || threadsInSight.contains(row.id.thread)
            }

            /// Where the row the keys are on is in the list.
            var index: Int? {
                cursor.target.flatMap { row in cursor.rows.firstIndex { $0.id == row.id } }
            }
        }

        /// The pages as `MailWindow` shows them, without the rail and the bar.
        private struct Stage: View {
            @Bindable var window: Window
            let session: AppSession
            @State private var feed = FeedPosts()
            @State private var groups = ExpandedGroups()
            @State private var scrolls = ScrollPlaces()

            var body: some View {
                Pages(
                    session: session, nav: window.nav, feed: feed, feedSeen: window.feedSeen, expandedGroups: $groups,
                    kept: scrolls.kept(.init(place: window.nav.place, inbox: window.nav.activeProfile)),
                    search: window.search,
                    searchFocus: 0, read: { window.nav.open($0) }, leaveSearch: { window.nav.leaveSearch() },
                    openAISettings: {}, fixSync: { _ in }, accountsSignInStarted: {}
                )
                .onScrollTargetVisibilityChange(idType: ListRowID.self, threshold: 0.99) { window.inSight = Set($0) }
                .onScrollTargetVisibilityChange(idType: String.self, threshold: 0.99) {
                    window.threadsInSight = Set($0)
                }
                .modifier(
                    KeysInWindow(
                        nav: $window.nav, cursor: window.cursor, picks: window.picks,
                        act: { action, id in
                            window.nav.back()
                            Task { await window.store.perform(action, together: [id]) }
                        }, openSearch: { window.nav.openSearch() })
                )
                .modifier(PicksInWindow(picks: window.picks, nav: window.nav))
                // An offscreen window is never the key one, and the Feed marks what is read only while it is looked at.
                .environment(\.appearsActive, true)
                .environment(\.scenePhase, .active)
            }
        }

        /// Mails as text, so none needs a web page.
        private static func sample(threads: Int? = nil) -> SampleData {
            var data = threads.map(LongListTests.sample) ?? .bundled
            for index in data.messages.indices { data.messages[index].html = nil }
            return data
        }

        // MARK: Every list

        @Test func everyListSaysWhichRowsItHas() async throws {
            let window = try await Window(Self.sample())
            defer { window.close() }
            let places: [Place] = [
                .tab(.home), .tab(.tasks), .tab(.notifications), .tab(.receipts), .screening, .toReply, .pinned,
                .snoozed, .drafts, .inbox,
            ]
            for place in places {
                try await window.show(place)
                #expect(window.cursor.list?.place == place && !window.cursor.rows.isEmpty, "\(place)")
                #expect(window.cursor.chosen == nil, "\(place)")
                try await window.type("j")
                #expect(window.index == 0 && window.cursor.chosen == window.cursor.rows.first?.id, "\(place)")
                #expect(window.seesChosen, "\(place): \(window.inSight.count) rows in sight")
            }
            // Settings has none; the last list's aren't its.
            try await window.show(.settings)
            try await window.type("j")
            #expect(window.nav.place == .settings && window.nav.reading == nil)
        }

        /// A letter on a group's row is about every mail in it.
        @Test func aGroupsRowStandsForEachOfItsMails() async throws {
            var data = Self.sample()
            // Each mail twice, from the same sender and about the same thing.
            data.threads = data.threads.flatMap { thread in
                var thread = thread
                let group = thread.event?.group ?? thread.id
                thread.event?.group = group
                var again = thread
                again.id += "_again"
                again.lastMessageAt -= 60
                return [thread, again]
            }
            let window = try await Window(data)
            defer { window.close() }
            for place in [Place.tab(.notifications), .tab(.tasks), .screening] {
                try await window.show(place)
                let groups = window.cursor.rows.filter { $0.threads.count > 1 }
                #expect(!groups.isEmpty, "\(place)")
                for row in groups {
                    let mail = try #require(row.mail)
                    #expect(row.threads.contains(mail) && row.threads.contains(mail + "_again"), "\(place): \(row)")
                }
            }
        }

        // MARK: Down a long list

        @Test(arguments: [Place.tab(.home), .tab(.notifications), .screening, .inbox])
        func theChosenRowStaysInSight(place: Place) async throws {
            let window = try await Window(Self.sample(threads: 1400))
            defer { window.close() }
            try await window.show(place)
            #expect(window.cursor.rows.count > 40, "\(window.cursor.rows.count) rows")
            // As fast as a key held down repeats.
            for _ in 0..<30 { try await window.type("j", every: .milliseconds(30)) }
            try await window.settle()
            #expect(window.index == 29)
            #expect(window.seesChosen)
            for _ in 0..<12 { try await window.type("k", every: .milliseconds(30)) }
            try await window.settle()
            #expect(window.index == 17)
            #expect(window.seesChosen)
            // To the end and on from there.
            try await window.press(NSEndFunctionKey)
            try await window.settle()
            #expect(window.cursor.target == nil, "it stayed behind")
            try await window.type("k")
            let last = window.cursor.rows.count - 1
            #expect((window.index ?? 0) > last - 25, "row \(window.index ?? -1) of \(last)")
            #expect(window.seesChosen)
            for _ in 0..<30 { try await window.type("j", every: .milliseconds(30)) }
            try await window.settle()
            #expect(window.index == last && window.seesChosen)
        }

        @Test func aLetterIsNotForARowScrolledAway() async throws {
            let window = try await Window(Self.sample(threads: 800))
            defer { window.close() }
            try await window.type("jj")
            let rows = window.cursor.rows
            #expect(window.cursor.target?.id == rows[1].id)
            try await window.scrollByHand(pages: 2)
            #expect(!window.inSight.isEmpty && !window.inSight.contains(rows[1].id), "it went out of sight")
            #expect(window.cursor.target == nil && window.cursor.chosen == rows[1].id)
            try await window.type("e")
            #expect(window.cursor.rows == rows)
            // The next key starts where they are.
            try await window.type("j")
            #expect((window.index ?? 0) > 5 && window.seesChosen)
        }

        /// Clicked to by the rail, a page has its own keys at once.
        @Test func anotherPageHasNoPanelOverIt() async throws {
            let window = try await Window(Self.sample())
            defer { window.close() }
            try await window.type("?j")
            #expect(window.cursor.chosen == nil, "the panel's while it is open")
            try await window.show(.pinned)
            try await window.type("j")
            #expect(window.cursor.chosen != nil && window.cursor.chosen == window.cursor.rows.first?.id)
        }

        // MARK: The Feed

        /// Which post the Feed itself has at its top, whatever the keys last asked for.
        private func top(_ window: Window) -> String? {
            window.cursor.scrolledByHand()
            return window.cursor.target?.mail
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
            try await waitUntil("the Feed is back at it") { top(window) == last }
            try await window.settle()
            #expect(top(window) == last)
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

        // MARK: Sorting

        @Test func oneKeyAfterAnotherSortsAList() async throws {
            let window = try await Window(Self.sample(threads: 800))
            defer { window.close() }
            let before = window.cursor.rows
            try await window.type("jjee")
            #expect(window.cursor.rows.count == before.count - 2)
            #expect(window.cursor.target?.id.thread == before[3].id.thread, "the row in their place")
            #expect(window.seesChosen)
            try await window.type("z")
            #expect(window.cursor.target?.id.thread == before[2].id.thread)
            try await window.type("z")
            #expect(window.cursor.target?.id.thread == before[1].id.thread)
            #expect(window.cursor.rows.map(\.id.thread) == before.map(\.id.thread))
        }

        @Test func readingGoesOnThroughTheListAndComesBackToItsPlace() async throws {
            let window = try await Window(Self.sample(threads: 800))
            defer { window.close() }
            let rows = window.cursor.rows
            for _ in 0..<20 { try await window.type("j", every: .milliseconds(30)) }
            try await window.settle()
            try await window.press("\r")
            #expect(window.nav.reading == rows[19].mail)
            // Far enough that the list, back, has to go there.
            for _ in 0..<15 { try await window.type("j", every: .milliseconds(60)) }
            let open = try #require(window.nav.reading)
            #expect(open == rows[34].mail)
            try await window.type("u")
            try await window.settle()
            #expect(window.nav.reading == nil)
            // Read, it went to what they have seen; the next unread one is theirs, or the mail itself where it stays.
            #expect(window.cursor.target != nil && window.seesChosen)
            #expect([rows[34].id.thread, rows[35].id.thread].contains(window.cursor.target?.id.thread))
        }

        /// Search has keys of its own among its results; from one that is open, J reads on through them.
        @Test func fromASearchsResultTheKeysGoToTheNextResult() async throws {
            let window = try await Window(Self.sample())
            defer { window.close() }
            window.nav.openSearch()
            try await window.settle()
            window.search.text = "from"
            try await waitUntil("it finds some") { window.search.hits.count > 2 }
            try await window.settle()
            let hits = window.search.hits.map(\.id)
            #expect(window.cursor.rows.map(\.mail) == hits)
            window.nav.open(hits[0])
            try await window.settle()
            try await window.type("jj")
            #expect(window.nav.reading == hits[2])
            try await window.type("k")
            #expect(window.nav.reading == hits[1])
            try await window.type("u")
            #expect(window.nav.place == .search && window.nav.reading == nil)
        }

        @Test func archivingTheOpenMailGoesBackToTheNextRow() async throws {
            let window = try await Window(Self.sample(threads: 800))
            defer { window.close() }
            let rows = window.cursor.rows
            try await window.type("jjo")
            #expect(window.nav.reading == rows[1].mail)
            try await window.type("e")
            try await window.settle()
            #expect(window.nav.reading == nil)
            #expect(!window.cursor.rows.contains { $0.id.thread == rows[1].id.thread })
            #expect(window.cursor.target?.id.thread == rows[2].id.thread)
        }
    }
#endif
