import AppKit
import SwiftUI
import Testing

@testable import UsualMailKit
@testable import UsualMailUI

/// "Archive all" at a section's title (`SectionTitle`, `ArchiveAll`): what it stands for in each list, and that it does
/// just that.
@MainActor
struct ArchiveAllTests {
    private struct Row: Identifiable {
        let id: String
        var mails: [String] = []
    }

    @Test func aSectionStandsForItsRowsMails() {
        let rows = TitledRows([
            (title: "New", rows: [Row(id: "a", mails: ["a", "b"]), Row(id: "c", mails: ["c"])]),
            (title: "Seen", rows: [Row(id: "d", mails: ["d"])]),
        ])
        let new = rows.section("New", \.mails)
        #expect(new.mails == ["a", "b", "c"], "a group's, every one")
        #expect(new.rows == [.row("a", section: "New"), .row("c", section: "New")])
        #expect(new.isOffered)
        let seen = rows.section("Seen", \.mails)
        #expect(seen.mails == ["d"] && !seen.isOffered, "one mail has its row's own ways")
        #expect(rows.section("Elsewhere", \.mails) == SectionMails())
        // A row of the same mail in two sections is two rows.
        #expect(seen.rows == [.row("d", section: "Seen")])
    }

    /// The mails the last action was on, once the server has done it.
    private func touched(_ store: MailStore) -> [String] {
        store.lastAction?.records.map(\.threadId) ?? []
    }

    private func window(_ view: some View, _ store: MailStore) -> ClickedWindow {
        ClickedWindow(view.environment(store), width: 700, height: 800)
    }

    /// On the first section's title of a page: "Archive all" at its right end.
    private let first = CGPoint(x: 700 - Theme.pageInset - 20, y: Theme.page.top + 8)

    @Test(arguments: [LongListTests.List.home, .receipts, .notifications])
    func eachListArchivesTheSectionPressed(_ list: LongListTests.List) async throws {
        var data = SampleData.bundled
        // Two unread receipts, so Receipts' first section has several too.
        for index in data.threads.indices where ["thr_6", "thr_17", "thr_18"].contains(data.threads[index].id) {
            data.threads[index].unread = data.threads[index].id != "thr_18"
        }
        let store = try await MailStore.sample(data, keepsActions: true)
        let today = CalendarDay(store.now, in: .current)
        let expected: [String] =
            switch list {
            case .home: HomeList(store.lists, inbox: nil, today: today, tasks: store.hasTasks).new.map(\.id)
            case .receipts:
                CategoryList(store.lists, tab: .receipts, inbox: nil, now: store.now).split.new.map(\.id)
            default:
                NotificationSections(
                    store.lists, inbox: nil, today: today, now: store.now, tasks: store.hasTasks
                ).parts.first?.rows.flatMap(\.threadIDs) ?? []
            }
        try #require(expected.count > 1, "\(list)")
        let window = window(LongListTests.view(list), store)
        defer { window.close() }
        try await Task.sleep(for: .milliseconds(700))
        try window.click(first.x, first.y)
        try await waitUntil("\(list)'s section is archived") { !self.touched(store).isEmpty }
        #expect(Set(touched(store)) == Set(expected) && touched(store).count == expected.count)
        #expect(store.lastAction?.action == .done)
        for id in expected { #expect(store.lists.thread(id: id)?.done ?? true) }
    }

    @Test func listsWhoseMailWaitsForSomethingOfferNone() async throws {
        let store = try await MailStore.sample(.bundled, keepsActions: true)
        let window = window(LongListTests.view(.screening), store)
        defer { window.close() }
        try await Task.sleep(for: .milliseconds(700))
        try window.click(first.x, first.y)
        try await Task.sleep(for: .milliseconds(200))
        #expect(store.lastAction == nil)
    }

    @Test func whileMailIsPickedItStandsBack() async throws {
        let store = try await MailStore.sample(.bundled, keepsActions: true)
        let picks = ListPicks()
        picks.show(["thr_1", "thr_2"].map { .init($0, id: .row($0)) }, in: .init(place: .tab(.home), inbox: nil))
        let section = SectionMails(rows: [.row("thr_1"), .row("thr_2")], mails: ["thr_1", "thr_2"])
        let window = ClickedWindow(
            SectionTitle(title: "New", section: section).padding(20).environment(\.listPicks, picks)
                .environment(store), width: 400, height: 60)
        defer { window.close() }
        picks.toggle(.row("thr_1"))
        try await Task.sleep(for: .milliseconds(300))
        try window.click(400 - 30, 30)
        try await Task.sleep(for: .milliseconds(200))
        #expect(store.lastAction == nil)
        picks.clear()
        try await Task.sleep(for: .milliseconds(300))
        try window.click(400 - 30, 30)
        try await waitUntil("both are archived") { self.touched(store) == ["thr_1", "thr_2"] }
    }

    // MARK: The Feed

    /// The Feed with every post seen has its marker at the top, and "Archive all" beside the marker's last words is for
    /// them.
    @Test func theFeedsMarkerArchivesThePostsAlreadySeen() async throws {
        var data = SampleData.bundled
        let posts = Set(data.threads.filter { $0.category == .newsletter && !$0.done }.map(\.id))
        for index in data.threads.indices where posts.contains(data.threads[index].id) {
            data.threads[index].unread = false
        }
        for index in data.messages.indices where posts.contains(data.messages[index].threadId) {
            data.messages[index].html = nil
        }
        let store = try await MailStore.sample(data, keepsActions: true)
        let marker = NSHostingView(rootView: FeedMarker().environment(store).frame(width: 400)).fittingSize.height
        // Its rule and the room around that are under the words (`FeedMarker`).
        let words = marker - (32 + 1 + 32 - FeedPostHeader.above) - 6
        let window = window(
            FeedView(inboxId: nil, posts: FeedPosts(), seen: FeedSeen(), open: { _ in }), store)
        defer { window.close() }
        try await Task.sleep(for: .milliseconds(700))
        try window.click(first.x, Theme.page.top + words)
        try await waitUntil("they are archived") { !self.touched(store).isEmpty }
        #expect(Set(touched(store)) == posts && posts.count > 1)
    }
}
