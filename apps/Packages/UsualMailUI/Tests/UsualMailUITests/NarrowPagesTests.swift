import AppKit
import SwiftUI
import Testing

@testable import UsualMailKit
@testable import UsualMailUI

/// The lists and a mail's page as narrow as on the smallest iPhone, with the largest text they have on a line and with
/// the largest there is, when what stood on a line stands under each other: nothing of them runs past their margins.
/// The parts are the iPhone's own but for the space beside them; pages that are another there aren't among them.
@MainActor
struct NarrowPagesTests {
    /// The width of the page around a list of 343 points, the iPhone's with 375 less its margins.
    private static let width: CGFloat = 343 + 2 * Theme.pageInset
    private static let height: CGFloat = 2_400

    private static func pages(_ store: MailStore) -> [(name: String, page: AnyView)] {
        let parcelway = SenderPage(
            SenderKey(inboxId: "inb_personal", address: "updates@parcelway.example"), store: store)
        return [
            ("Home", AnyView(HomeView(inboxId: nil, open: { _ in }))),
            ("Tasks", AnyView(TasksView(inboxId: nil, open: { _ in }))),
            (
                "Updates",
                AnyView(NotificationsView(inboxId: nil, expanded: .constant(ExpandedGroups()), open: { _ in }))
            ),
            ("Receipts", AnyView(CategoryListView(tab: .receipts, inboxId: nil, open: { _ in }))),
            ("Screening", AnyView(ScreeningView(inboxId: nil, act: { _, _ in }, open: { _ in }))),
            ("To reply", AnyView(ToReplyView(inboxId: nil, open: { _ in }))),
            ("Pinned", AnyView(RailListView(place: .pinned, inboxId: nil, open: { _ in }))),
            ("Snoozed", AnyView(RailListView(place: .snoozed, inboxId: nil, open: { _ in }))),
            ("Drafts", AnyView(DraftsView(inboxId: nil).environment(\.compose, ComposeAction { _ in }))),
            ("a sender", AnyView(SenderPageView(page: parcelway, name: "Parcelway", open: { _ in }))),
            ("a mail", AnyView(ReadingView(threadID: "thr_1"))),
            ("an invoice", AnyView(ReadingView(threadID: "thr_6"))),
        ]
    }

    /// The sample with the longest times a row has: a draft that goes out, and a mail that comes back, weeks from now.
    private static func sample() throws -> SampleData {
        var data = SampleData.bundled
        let later = data.now.addingTimeInterval(24 * 86_400)
        let draft = try #require(data.drafts.firstIndex { $0.state != .queued })
        (data.drafts[draft].state, data.drafts[draft].sendAt) = (.queued, later)
        let snoozed = try #require(data.threads.firstIndex { $0.comeBackAt != nil })
        data.threads[snoozed].comeBackAt = later
        return data
    }

    @Test(arguments: [DynamicTypeSize.xxxLarge, .accessibility5])
    func nothingRunsPastTheMargins(size: DynamicTypeSize) async throws {
        #expect(Theme.registerFonts().isEmpty)
        let store = try await MailStore.sample(try Self.sample())
        let shown = Self.pages(store).map { name, page in
            let window = ClickedWindow(
                page.environment(store).environment(\.colorScheme, .light).dynamicTypeSize(size)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top).background(.white),
                width: Self.width, height: Self.height)
            return (name, window)
        }
        defer { for (_, window) in shown { window.close() } }
        try await pause(.milliseconds(1_200))
        for (name, window) in shown {
            let picture = try Picture(window)
            let top = CGRect(x: 40, y: 0, width: 200, height: 150)
            #expect(picture.ink(in: top, darker: 225) != nil, "\(name) is empty")
            // Less than the margins: a row under the pointer, or what a picture has, may reach a little into them.
            for x in [0, Self.width - 12] {
                let past = picture.lines(in: CGRect(x: x, y: 0, width: 12, height: Self.height), darker: 225)
                #expect(past.isEmpty, "\(name) at \(size): \(past.prefix(3))")
            }
        }
    }
}
