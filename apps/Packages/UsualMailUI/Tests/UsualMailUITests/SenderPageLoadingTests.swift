import AppKit
import SwiftUI
import Testing

@testable import UsualMailKit
@testable import UsualMailUI

/// A sender's page in a window, against a server with more of their mail than one answer holds (`SenderPageView`): what
/// it asks for and when, and that nothing else is asked of it while something is done to all their mail.
@MainActor
@Suite(.serialized)
struct SenderPageLoadingTests {
    nonisolated private static let key = SenderKey(inboxId: "inb_northwind", address: "offers@bulk.example")

    private func store(_ server: Server) async throws -> MailStore {
        let client = APIClient(
            server: try ServerAddress(parsing: "mail.example.com"), token: "none", transport: server)
        let store = MailStore(client: client, local: try await LocalStore.sample(.bundled))
        await store.loadFromDisk()
        return store
    }

    private func window(_ page: SenderPage, _ store: MailStore, picks: ListPicks = ListPicks()) -> ClickedWindow {
        ClickedWindow(
            SenderPageView(page: page, name: "Bulk Offers", open: { _ in })
                .environment(\.listPicks, picks)
                .environment(\.keptScroll, ScrollPlaces().kept(.init(place: .sender(Self.key), inbox: nil)))
                .environment(store), width: 500, height: 800)
    }

    private func list(in view: NSView) -> NSScrollView? {
        view as? NSScrollView ?? view.subviews.lazy.compactMap { list(in: $0) }.first
    }

    @Test func moreOfItIsAskedForAsItsEndComesNear() async throws {
        let server = Server(120)
        let store = try await store(server)
        let page = store.senderPage(Self.key)
        let window = window(page, store)
        defer { window.close() }
        try await waitUntil("the newest are there") { page.threads.count == 50 }
        try await Task.sleep(for: .milliseconds(400))
        #expect(server.asked(.threads) == 1, "its end is far away")
        let list = try #require(list(in: window.host))
        for _ in 0..<60 where page.threads.count == 50 {
            list.pageDown(nil)
            try await Task.sleep(for: .milliseconds(50))
        }
        try await waitUntil("the next ones are there") { page.threads.count == 100 }
        #expect(server.asked(.threads) == 2)
    }

    /// Thrown away one by one, or on another device: with no row left there is no end to come near.
    @Test func withNoneLeftToSeeTheNextOnesAreAskedFor() async throws {
        let server = Server(60)
        let store = try await store(server)
        let page = store.senderPage(Self.key)
        let window = window(page, store)
        defer { window.close() }
        try await waitUntil("the newest are there") { page.threads.count == 50 }
        await store.receive(
            page.threads.map { thread in
                var thread = thread
                (thread.trashed, thread.version) = (true, thread.version + 1)
                return .threadChanged(thread)
            })
        try await waitUntil("the others are there") { page.threads.map(\.id) == (51...60).map { "many_\($0)" } }
        #expect(!page.hasMore)
    }

    /// The end of the list says what went wrong, not a wheel that turns for ever, and its button asks again.
    @Test func whenTheNextOnesDoNotComeItsEndSaysSo() async throws {
        #expect(Theme.registerFonts().isEmpty)
        let server = Server(60)
        let store = try await store(server)
        let page = store.senderPage(Self.key)
        await page.load()
        server.isAway = true
        let window = window(page, store)
        defer { window.close() }
        let list = try #require(list(in: window.host))
        for _ in 0..<60 where page.moreFailure == nil {
            list.pageDown(nil)
            try await Task.sleep(for: .milliseconds(50))
        }
        try #require(page.moreFailure != nil)
        for _ in 0..<5 {
            list.pageDown(nil)
            try await Task.sleep(for: .milliseconds(50))
        }
        let asked = server.asked(.threads)
        try #require(page.threads.count == 50 && asked == 2)
        server.isAway = false
        for y in stride(from: CGFloat(790), to: 690, by: -6) where server.asked(.threads) == asked {
            try window.click(250, y)
            try await Task.sleep(for: .milliseconds(50))
        }
        try await waitUntil("the others are there") { page.threads.count == 60 && page.moreFailure == nil }
    }

    @Test func backOnItNothingIsAskedForAgain() async throws {
        let server = Server(3)
        let store = try await store(server)
        let page = store.senderPage(Self.key)
        await page.load()
        try #require(server.asked(.mail) == 1 && server.asked(.threads) == 1)
        let picks = ListPicks()
        let window = window(page, store, picks: picks)
        defer { window.close() }
        try await waitUntil("its rows are there") { picks.rows.count == 3 }
        try await Task.sleep(for: .milliseconds(300))
        #expect(server.asked(.mail) == 1 && server.asked(.threads) == 1)
    }

    /// While all of it is archived the other offers stand back: blocking them meanwhile would archive it twice.
    @Test func oneThingIsDoneToItAtATime() async throws {
        #expect(Theme.registerFonts().isEmpty)
        let server = Server(3)
        let store = try await store(server)
        let page = store.senderPage(Self.key)
        await page.load()
        let window = window(page, store)
        defer { window.close() }
        try await Task.sleep(for: .milliseconds(700))
        try window.press(.archive, on: page)
        try await waitUntil("the server is archiving it") { server.asked(.actions) == 1 }
        try #require(page.acting == .done)
        try await Task.sleep(for: .milliseconds(400))
        try window.press(.block, on: page)
        try await Task.sleep(for: .milliseconds(200))
        #expect(server.asked(.block) == 0)
        server.letGo()
        try await waitUntil("it is archived") { page.acting == nil }
        try await Task.sleep(for: .milliseconds(400))
        try window.press(.block, on: page)
        try await waitUntil("now they are blocked") { server.asked(.block) == 1 }
    }

    /// An archived mail is dimmed among the others and an unread one stands out: the page has no New and Seen.
    @Test func itsRowsSayWhichAreArchivedAndWhichUnread() {
        for (done, unread) in [(false, false), (true, false), (false, true)] {
            var thread = Server(1).threads[0]
            (thread.done, thread.unread) = (done, unread)
            let row = SenderPageView.row(thread, inbox: nil, now: thread.lastMessageAt, when: "") {}
            #expect(row.dims == done && row.strong == unread)
        }
    }

    /// Shows the alert on the screen for about a second (a sheet can't be kept off it, known-issues.md), so it runs
    /// only with `USUAL_MAIL_ONSCREEN_TESTS=1` (apps-tests.md).
    @Test(.enabled(if: ProcessInfo.processInfo.environment["USUAL_MAIL_ONSCREEN_TESTS"] == "1"))
    func throwingAllOfItAwayAsksFirst() async throws {
        #expect(Theme.registerFonts().isEmpty)
        let store = try await MailStore.sample(.bundled, keepsActions: true)
        let page = store.senderPage(SenderKey(inboxId: "inb_northwind", address: "ines@lumen.example"))
        await page.load()
        try #require(page.mail?.threads == 2)
        let window = window(page, store)
        defer { window.close() }
        try await Task.sleep(for: .milliseconds(700))
        try window.press(.trash, on: page)
        func buttons(in view: NSView) -> [NSButton] {
            (view as? NSButton).map { [$0] } ?? view.subviews.flatMap { buttons(in: $0) }
        }
        var red: NSButton?
        try await waitUntil("it asks") {
            red = NSApp.windows.filter { $0 !== window.host.window }.compactMap(\.contentView).flatMap(buttons)
                .first { $0.title == "Move to Trash" }
            return red != nil
        }
        #expect(page.mail?.threads == 2 && page.acting == nil)
        red?.performClick(nil)
        try await waitUntil("both are thrown away") { page.mail?.threads == 0 }
    }

    // MARK: The server

    /// A server with `count` mails of one sender's, given out as many at a time as it is asked for. Archiving all of
    /// them waits until it is let go.
    private final class Server: HTTPTransport, @unchecked Sendable {
        enum Route: String {
            case mail, threads, actions, block
        }

        let threads: [MailThread]
        private let lock = NSLock()
        private var asked: [Route] = []
        private var isHeld = true
        private var away = false

        /// It takes no request for more of the mail.
        var isAway: Bool {
            get { lock.withLock { away } }
            set { lock.withLock { away = newValue } }
        }

        init(_ count: Int) {
            let now = SampleData.bundled.now
            threads = (1...count).map { number in
                MailThread(
                    id: "many_\(number)", inboxId: key.inboxId, subject: "Offer \(number)",
                    lastMessageAt: now.addingTimeInterval(-60 * Double(number)), unread: false,
                    category: .conversation, sender: key.address)
            }
        }

        func asked(_ route: Route) -> Int { lock.withLock { asked.count { $0 == route } } }

        func letGo() { lock.withLock { isHeld = false } }

        func data(for request: URLRequest) async throws -> (Data, HTTPURLResponse) {
            let url = try #require(request.url)
            guard url.path.hasPrefix("/v1/senders/"), let route = Route(rawValue: url.lastPathComponent) else {
                throw URLError(.cannotConnectToHost)
            }
            lock.withLock { asked.append(route) }
            let answer: Data
            switch route {
            case .mail: answer = try MailJSON.encoder().encode(mail(open: threads.count))
            case .threads:
                if isAway { throw URLError(.cannotConnectToHost) }
                let query = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
                func number(_ name: String) -> Int? { query.first { $0.name == name }?.value.flatMap(Int.init) }
                let (start, size) = (number("cursor") ?? 0, try #require(number("limit")))
                let end = min(start + size, threads.count)
                answer = try MailJSON.encoder().encode(
                    Page(items: Array(threads[start..<end]), nextCursor: end < threads.count ? "\(end)" : nil))
            case .actions:
                while lock.withLock({ isHeld }) { try await Task.sleep(for: .milliseconds(5)) }
                answer = try MailJSON.encoder().encode(SenderActResult(changed: threads.count, sender: mail(open: 0)))
            case .block: throw URLError(.cannotConnectToHost)
            }
            let response = HTTPURLResponse(
                url: url, statusCode: 200, httpVersion: nil, headerFields: ["Content-Type": "application/json"])
            return (answer, try #require(response))
        }

        private func mail(open: Int) -> SenderMail {
            SenderMail(
                inboxId: key.inboxId, address: key.address, name: "Bulk Offers", standing: .letIn,
                threads: threads.count, open: open, messages: threads.count)
        }

        func stream(for request: URLRequest) async throws -> (HTTPURLResponse, AsyncThrowingStream<Data, any Error>) {
            throw URLError(.cannotConnectToHost)
        }
    }
}

extension ClickedWindow {
    /// Presses one of a sender's page's offers, which are under who they are and one line of how much it is.
    @MainActor
    fileprivate func press(_ offer: SenderOffer, on page: SenderPage) throws {
        let mail = try #require(page.mail)
        let sendsLists = page.threads.contains { $0.category == .newsletter || $0.category == .notification }
        let offers = SenderOffer.all(for: mail, sendsLists: sendsLists)
        let sizes = offers.map { offer in
            let label = PaperButtonLabel(title: offer.title(for: mail), icon: offer.icon)
            return NSHostingView(rootView: label).fittingSize
        }
        let frames = FlowLayout().arrange(sizes, width: host.bounds.width - 2 * Theme.pageInset).frames
        let frame = frames[try #require(offers.firstIndex(of: offer), "\(offer) isn't offered")]
        try click(Theme.pageInset + frame.midX, Theme.page.top + 32 + 14 + 15 + 14 + frame.midY)
    }
}
