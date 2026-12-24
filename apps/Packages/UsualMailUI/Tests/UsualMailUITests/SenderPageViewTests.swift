import AppKit
import SwiftUI
import Testing

@testable import UsualMailKit
@testable import UsualMailUI

/// A sender's page in a window (`SenderPageView`): it loads by itself, page after page, its rows are there to be picked
/// and its offers do what they say; it is kept while a mail is read from it (`KeptSenderPage`); and a window opens it
/// only where the server knows senders (`SendersInWindow`).
@MainActor
@Suite(.serialized)
struct SenderPageViewTests {
    private static let parcelway = SenderKey(inboxId: "inb_personal", address: "updates@parcelway.example")
    private static let place = ScrollPlaces.Key(place: .sender(parcelway), inbox: nil)

    /// The page as the window shows it, over `store`.
    private func window(_ page: SenderPage, _ store: MailStore, picks: ListPicks) -> ClickedWindow {
        ClickedWindow(
            SenderPageView(page: page, name: "Parcelway", open: { _ in })
                .environment(\.listPicks, picks)
                .environment(\.keptScroll, ScrollPlaces().kept(Self.place))
                .environment(store), width: 500, height: 800)
    }

    @Test func itFillsItselfAndItsRowsArePicked() async throws {
        let store = try await MailStore.sample(.bundled, keepsActions: true)
        let ines = SenderKey(inboxId: "inb_northwind", address: "ines@lumen.example")
        let (page, picks) = (store.senderPage(ines), ListPicks())
        #expect(page.mail == nil)
        let window = ClickedWindow(
            SenderPageView(page: page, name: "Ines", open: { _ in })
                .environment(\.listPicks, picks)
                .environment(\.keptScroll, ScrollPlaces().kept(.init(place: .sender(ines), inbox: nil)))
                .environment(store), width: 500, height: 800)
        defer { window.close() }
        try await waitUntil("its rows are there") { picks.rows.map(\.threads) == [["thr_14"], ["thr_13"]] }
        // The archived one is in none of the store's lists: the page's rows say what it is.
        #expect(store.lists.thread(id: "thr_13") == nil)
        picks.pickAll()
        #expect(picks.mails(in: store).map(\.id) == ["thr_14", "thr_13"])
        picks.act(.trash, in: store, index: TaskRowIndex())
        try await waitUntil("both are gone") { picks.rows.isEmpty && page.mail?.threads == 0 }
    }

    /// The first offer is under who they are and how much it is.
    @Test func itsFirstOfferArchivesAllOfIt() async throws {
        let store = try await MailStore.sample(.bundled, keepsActions: true)
        let page = store.senderPage(Self.parcelway)
        let window = window(page, store, picks: ListPicks())
        defer { window.close() }
        try await waitUntil("it says how much it is") { page.mail?.open == 4 }
        try await Task.sleep(for: .milliseconds(700))
        let offers = Theme.page.top + 32 + 14 + 15 + 14
        try window.click(Theme.pageInset + 40, offers + 14)
        try await waitUntil("it counts as archived at once") { page.mail?.open == 0 }
        try await waitUntil("it is") { page.acting == nil && page.threads.allSatisfy(\.done) }
        #expect(page.threads.count == 4)
        #expect(store.lastAction?.action == .done && store.lastAction?.count == 4, "one step to undo")
    }

    @Test func whyItCouldntBeHadIsSaidAndItCanBeTriedAgain() async throws {
        let transport = Unreachable()
        let client = APIClient(
            server: try ServerAddress(parsing: "mail.example.com"), token: "none", transport: transport)
        let store = MailStore(client: client, local: try await LocalStore.sample(.bundled))
        await store.loadFromDisk()
        let page = store.senderPage(Self.parcelway)
        let window = window(page, store, picks: ListPicks())
        defer { window.close() }
        try await waitUntil("it says why") { page.failure != nil }
        #expect(page.mail == nil && page.threads.isEmpty)
        try await Task.sleep(for: .milliseconds(700))
        // Asked once, not again and again; and once more by the button under the words, in the middle.
        let asked = transport.asked
        try #require(asked == 2, "how much, and the first of it")
        for y in stride(from: 100.0, through: 160, by: 10) where transport.asked == asked {
            try window.click(250, y)
            try await Task.sleep(for: .milliseconds(60))
        }
        try await waitUntil("it asked again") { transport.asked == asked * 2 }
    }

    /// No server there, counting what it was asked.
    private final class Unreachable: HTTPTransport, @unchecked Sendable {
        private let lock = NSLock()
        private var count = 0
        var asked: Int { lock.withLock { count } }

        func data(for request: URLRequest) async throws -> (Data, HTTPURLResponse) {
            lock.withLock { count += 1 }
            throw URLError(.cannotConnectToHost)
        }

        func stream(for request: URLRequest) async throws -> (HTTPURLResponse, AsyncThrowingStream<Data, any Error>) {
            throw URLError(.cannotConnectToHost)
        }
    }

    /// An open mail's details end with the way to the page, on a message from the sender the thread began with.
    @Test func aMailsDetailsLeadThere() async throws {
        let store = try await MailStore.sample(.bundled)
        let messages = SampleData.bundled.messages.filter { $0.threadId == "thr_1" }
        let inbox = store.lists.inbox(id: "inb_northwind")
        let theirs = try #require(messages.first { $0.from.email == "dana@lumen.example" })
        let own = try #require(messages.first { $0.from.email != "dana@lumen.example" })
        _ = await store.open(threadID: "thr_1")
        func height(_ message: Message, _ open: OpenSenderAction?) -> CGFloat {
            NSHostingView(
                rootView: MessageDetails(message: message, inbox: inbox).environment(\.openSender, open)
                    .environment(store).frame(width: 500)
            ).fittingSize.height
        }
        let open = OpenSenderAction { _ in }
        #expect(height(theirs, open) > height(theirs, nil) + 10)
        #expect(height(own, open) == height(own, nil), "one's own answer in it isn't theirs")
    }

    // MARK: Kept

    @Test func thePageOnShowIsKeptUntilTheWindowGoesElsewhere() async throws {
        let store = try await MailStore.sample(.bundled)
        let kept = KeptSenderPage()
        let page = kept.page(for: Self.parcelway, in: store)
        #expect(kept.page(for: Self.parcelway, in: store) === page, "back from a mail read there")
        kept.forget(except: Self.parcelway)
        #expect(kept.page(for: Self.parcelway, in: store) === page)
        kept.forget(except: nil)
        #expect(kept.page(for: Self.parcelway, in: store) !== page, "left, it starts afresh")
        let other = SenderKey(inboxId: "inb_harbor", address: Self.parcelway.address)
        #expect(kept.page(for: other, in: store).key == other)
    }

    // MARK: The way there

    @MainActor
    @Observable
    fileprivate final class Place {
        var nav = Navigation()
        @ObservationIgnored var open: OpenSenderAction?
    }

    private struct Probe: View {
        let place: Place
        @Environment(\.openSender) private var openSender

        var body: some View {
            let _ = place.open = openSender
            Color.clear
        }
    }

    private struct Stage: View {
        @Bindable var place: Place

        var body: some View {
            Probe(place: place).modifier(SendersInWindow(nav: $place.nav))
        }
    }

    @Test func aWindowOpensItWhereTheServerKnowsSenders() async throws {
        let store = try await heldStore()
        let place = Place()
        let window = ClickedWindow(Stage(place: place).environment(store), width: 100, height: 100)
        defer { window.close() }
        #expect(place.open == nil, "nothing is known of the server yet")
        store.serverInfo = ServerInfo(name: "usual-mail", version: "0.3.0", apiVersion: 1)
        try await Task.sleep(for: .milliseconds(100))
        #expect(place.open == nil, "an older one has no such page")
        store.serverInfo = ServerInfo(name: "usual-mail", version: "0.4.0", apiVersion: 1, senderMail: true)
        try await waitUntil("it can be opened") { place.open != nil }
        let link = try #require(store.lists.thread(id: "thr_19").flatMap(SenderLink.init))
        place.open?(link)
        #expect(place.nav.sender == .init(key: Self.parcelway, name: link.name))
    }
}
