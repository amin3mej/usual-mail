import Foundation
import Testing

@testable import UsualMailKit

/// A sender's page (docs/contract-senders.md): how much they sent, their mail listed, and what is done to all of it,
/// kept right while mail comes and goes.
@MainActor
struct SenderPageTests {
    private static let counts = "GET /v1/senders/mail"
    private static let threads = "GET /v1/senders/threads"
    private let bulk = SampleData.bulkSender

    private func opened(_ server: SampleServer) async throws -> (MailStore, SenderPage) {
        let store = try await filledStore(server)
        let page = store.senderPage(bulk)
        await page.load()
        return (store, page)
    }

    /// Waits until the page has asked again how much it is, and has the answer.
    private func recounted(_ page: SenderPage, _ server: SampleServer) async throws {
        try await waitUntil("the server's counts are here") { page.mail == server.senderMail(page.key) }
    }

    @Test func itCountsAllAndListsTheNewest() async throws {
        let server = SampleServer(.many(120), bulk: true)
        let store = try await filledStore(server)
        let page = store.senderPage(bulk)
        #expect(page.mail == nil && page.threads.isEmpty && page.failure == nil)
        await page.load()
        let mail = try #require(page.mail)
        #expect(mail.threads == 120 && mail.open == 120 && mail.unread == 120 && mail.name == "Bulk Offers")
        #expect(page.threads.map(\.id) == SampleData.manyIDs(1...50) && page.hasMore)

        await page.loadMore()
        #expect(page.threads.count == 100 && page.hasMore)
        // Asked for twice at once, as a list near its end does, the next ones come once.
        async let first: Void = page.loadMore()
        async let second: Void = page.loadMore()
        _ = await (first, second)
        #expect(page.threads.map(\.id) == SampleData.manyIDs(1...120) && !page.hasMore)
        #expect(server.asked(Self.threads) == 3)
        await page.loadMore()
        #expect(server.asked(Self.threads) == 3)
        // Kept on the device like any mail looked at.
        #expect(try await store.local.thread(id: "many_120") != nil)
    }

    @Test func doneAndScreenedOnesAreInItAndTrashedOnesNot() async throws {
        var data = SampleData.many(4)
        for (id, change) in [
            ("many_1", { $0.done = true }), ("many_2", { $0.trashed = true }), ("many_3", { $0.screened = true }),
        ] as [(String, (inout MailThread) -> Void)] {
            change(&data.threads[data.threads.firstIndex { $0.id == id }!])
        }
        let (_, page) = try await opened(SampleServer(data, bulk: true))
        #expect(page.threads.map(\.id) == ["many_1", "many_3", "many_4"])
        #expect(page.mail?.threads == 3 && page.mail?.open == 2)
    }

    @Test func aMailOfTheirsIsFoundWhereverItIs() async throws {
        var data = SampleData.many(3)
        data.threads[data.threads.firstIndex { $0.id == "many_2" }!].done = true
        let (store, page) = try await opened(SampleServer(data, bulk: true))
        #expect(store.lists.thread(id: "many_2") == nil, "archived, it is in no list")
        #expect(page.thread(id: "many_2")?.done == true && page.thread(id: "many_1")?.done == false)
        await store.perform(.trash, on: ["many_1"])
        #expect(page.thread(id: "many_1") == nil)
        await store.undoLastAction()
        #expect(page.thread(id: "many_1") != nil)
        #expect(page.thread(id: "thr_1") == nil, "somebody else's")
    }

    /// The server tells who they are from their newest mail.
    @Test func withNoneOfTheirMailLeftItStillSaysWhoTheyAre() async throws {
        let server = SampleServer(.many(3), bulk: true)
        let (_, page) = try await opened(server)
        await page.act(.trash)
        try #require(server.senderMail(bulk).threads == 0 && server.senderMail(bulk).name == nil)
        #expect(page.mail?.threads == 0 && page.mail?.name == "Bulk Offers")
        // Asked again how much there is, still.
        let answered = server.answers(Self.counts)
        page.recount()
        try await waitUntil("it asked again") { server.answers(Self.counts) > answered }
        #expect(page.mail?.name == "Bulk Offers")

        // Their picture too; and what the server does say counts.
        let picture = SenderPicture(picture: "/v1/avatars/0123456789abcdef0123456789abcdef", fit: .fill, size: 64)
        func told(_ name: String?, _ picture: SenderPicture?, threads: Int) -> SenderMail {
            SenderMail(
                inboxId: bulk.inboxId, address: bulk.address, name: name, avatar: picture, standing: .letIn,
                threads: threads)
        }
        page.take(told("Bulk", picture, threads: 1))
        page.take(told(nil, nil, threads: 0))
        #expect(page.mail?.name == "Bulk" && page.mail?.avatar == picture && page.mail?.threads == 0)
        page.take(told("Offers", nil, threads: 1))
        #expect(page.mail?.name == "Offers" && page.mail?.avatar == nil)
    }

    @Test func anActionOnAllOfItShowsAtOnceAndIsCountedOnce() async throws {
        let server = SampleServer(.many(120), bulk: true)
        let (store, page) = try await opened(server)
        let gate = server.hold("POST /v1/senders/actions")
        let archiving = Task { await page.act(.done) }
        try await waitUntil("the listed ones are done") { page.threads.allSatisfy(\.done) }
        #expect(page.acting == .done && page.mail?.open == 0 && page.mail?.threads == 120)
        try await waitUntil("it was asked") { server.asked("POST /v1/senders/actions") == 1 }
        // Nothing else is begun meanwhile.
        await page.act(.trash)
        #expect(server.asked("POST /v1/senders/actions") == 1)
        await gate.open()
        await archiving.value
        #expect(page.acting == nil && page.mail?.open == 0 && page.mail?.unread == 120)

        // Its events count nothing twice, for the ones the page never had either.
        let batch = try #require(store.lastAction?.sender?.batch)
        await store.receive(server.events(of: batch))
        #expect(page.mail?.threads == 120 && page.mail?.open == 0 && page.threads.count == 50)

        await page.act(.read)
        #expect(page.mail?.unread == 0 && page.threads.allSatisfy { !$0.unread })
        await page.act(.trash)
        #expect(page.threads.isEmpty && page.mail?.threads == 0 && page.mail?.messages == 0)
    }

    @Test func undoBringsItBackAndAsksAgainHowMuchItIs() async throws {
        let server = SampleServer(.many(120), bulk: true)
        let (store, page) = try await opened(server)
        await page.act(.trash)
        let batch = try #require(store.lastAction?.sender?.batch)
        await store.receive(server.events(of: batch))
        #expect(page.threads.isEmpty)
        await store.undoLastAction()
        #expect(page.threads.map(\.id) == SampleData.manyIDs(1...50))
        // Asked again, whether or not its events arrive.
        try await recounted(page, server)
        await store.receive(server.events(of: batch))
        try await recounted(page, server)
        #expect(page.mail?.threads == 120 && page.mail?.open == 120)
    }

    /// Nothing this device has of theirs changed, so only the undo itself says there is something to ask.
    @Test func undoneForOlderMailItIsCountedAgainToo() async throws {
        var data = SampleData.many(60)
        for number in 1...60 {
            let index = try #require(data.threads.firstIndex { $0.id == "many_\(number)" })
            (data.threads[index].unread, data.threads[index].done) = (number > 50, number > 50)
        }
        let server = SampleServer(data, bulk: true)
        let (store, page) = try await opened(server)
        #expect(page.mail?.unread == 10 && page.threads.allSatisfy { !$0.unread })
        await page.act(.read)
        #expect(page.mail?.unread == 0)
        await store.undoLastAction()
        try await waitUntil("they are unread again") { page.mail?.unread == 10 }
    }

    @Test func aRefusalPutsItBack() async throws {
        let server = SampleServer(.many(20), bulk: true)
        let (store, page) = try await opened(server)
        server.failOnce("POST /v1/senders/actions", with: .noConnection)
        await page.act(.trash)
        #expect(page.acting == nil && page.threads.count == 20 && page.mail?.threads == 20)
        #expect(store.refusedAsk?.count == 20)
        // It may have been done though the answer was lost: asked again.
        let asked = server.asked(Self.counts)
        try await waitUntil("asked again") { server.asked(Self.counts) > asked }
    }

    @Test func itFollowsWhatHappensToTheirMail() async throws {
        let server = SampleServer(.many(60), bulk: true)
        let (store, page) = try await opened(server)
        // What it works out by itself, before the server says.
        let gate = server.hold(Self.counts)
        // Archived here: counted at once.
        await store.perform(.done, on: ["many_2"])
        #expect(page.mail?.open == 59 && page.threads.first { $0.id == "many_2" }?.done == true)
        // New mail of theirs, and somebody else's.
        let from = Address(name: "Bulk Offers", email: bulk.address)
        let new = MailThread(
            id: "many_new", inboxId: bulk.inboxId, subject: "One more", participants: [from],
            lastMessageAt: server.data.now, unread: true, category: .newsletter, sender: bulk.address)
        var others = new
        (others.id, others.sender) = ("other_new", "someone@else.example")
        server.state.withLock { $0.data.threads += [new, others] }
        await store.receive([.threadChanged(new), .threadChanged(others)])
        #expect(page.threads.first?.id == "many_new" && page.threads.count == 51)
        #expect(page.mail?.threads == 61 && page.mail?.open == 60)
        // Trashed elsewhere, then taken out of the trash again.
        await store.receive(.threadChanged(server.change("many_3") { $0.trashed = true }))
        #expect(!page.threads.contains { $0.id == "many_3" } && page.mail?.threads == 60)
        await store.receive(.threadChanged(server.change("many_3") { $0.trashed = false }))
        #expect(page.threads.contains { $0.id == "many_3" } && page.mail?.threads == 61)
        // Gone from the mailbox for good.
        server.state.withLock { state in state.data.threads.removeAll { $0.id == "many_4" } }
        await store.receive(.threadRemoved(threadId: "many_4", inboxId: bulk.inboxId))
        #expect(!page.threads.contains { $0.id == "many_4" } && page.mail?.threads == 60)
        // It is taken off once, whatever changes next.
        await store.receive(.threadChanged(server.change("many_5") { $0.unread = false }))
        #expect(page.mail?.threads == 60 && page.mail?.open == 59)
        await gate.open()
        try await recounted(page, server)
        #expect(page.mail?.threads == 60 && page.mail?.open == 59)
    }

    @Test func mailItDoesNotShowMakesItAskAgainOnceThatHasSettled() async throws {
        let server = SampleServer(.many(200), bulk: true)
        let (store, page) = try await opened(server)
        let asked = server.asked(Self.counts)
        for number in 101...200 {
            await store.receive(.threadChanged(server.change("many_\(number)") { $0.done = true }))
        }
        try await recounted(page, server)
        #expect(page.mail?.open == 100)
        #expect(server.asked(Self.counts) - asked < 50, "once it is quiet, not for each")
        // Someone else's mail asks nothing.
        let now = server.asked(Self.counts)
        await store.receive(.threadChanged(server.change("thr_1") { $0.done = true }))
        try await Task.sleep(for: SenderPage.quiet * 2)
        #expect(server.asked(Self.counts) == now)
    }

    @Test func lettingInAndBlockingShowsAtOnce() async throws {
        let server = SampleServer(.many(3), bulk: true)
        let (store, page) = try await opened(server)
        #expect(page.mail?.standing == .letIn)
        let other = store.senderPage(SenderKey(inboxId: "inb_northwind", address: "dana@lumen.example"))
        await other.load()
        let gate = server.hold("POST /v1/senders/block")
        let blocking = Task { await page.block() }
        try await waitUntil("it says so") { page.mail?.standing == .blocked }
        await gate.open()
        await blocking.value
        #expect(page.threads.allSatisfy { $0.done } && other.mail?.standing == .letIn)
        // Undone from the strip.
        await store.undoLastAction()
        #expect(page.mail?.standing == .letIn)

        await page.block()
        await page.letIn()
        #expect(page.mail?.standing == .letIn && store.lastAction?.words == "Unblocked.")
        await store.undoLastAction()
        #expect(page.mail?.standing == .blocked)

        // Refused.
        server.failOnce("POST /v1/senders/allow", with: .noConnection)
        await page.letIn()
        #expect(page.mail?.standing == .blocked)
        // Decided elsewhere, or from one of their mails.
        server.state.withLock { SampleServer.setBlocked(bulk, false, in: &$0) }
        await store.receive(
            .senderChanged(SenderChange(inboxId: bulk.inboxId, address: bulk.address, blocked: false)))
        #expect(page.mail?.standing == .letIn)
        await store.perform(.blockSender, on: ["many_2"])
        #expect(page.mail?.standing == .blocked)
        await store.undoLastAction()
        #expect(page.mail?.standing == .letIn)
        server.failOnce("POST /v1/actions", with: .noConnection)
        await store.perform(.blockSender, on: ["many_2"])
        #expect(page.mail?.standing == .letIn)
    }

    @Test func askingThemToStopShowsHowItStands() async throws {
        let server = SampleServer(.many(3), bulk: true)
        let (store, page) = try await opened(server)
        await page.unsubscribe()
        #expect(page.mail?.unsubscribe?.state == .working && page.mail?.standing == .blocked)
        let asked = server.requests.filter { $0.url?.path.hasSuffix("/unsubscribe") == true }
        #expect(asked.map(\.pathAndQuery) == ["/v1/threads/many_1/unsubscribe"])
        let done = server.moveUnsubscribe(bulk) { $0.state = .done }
        await store.receive(.unsubscribeChanged(done))
        #expect(page.mail?.unsubscribe == done)
        // An older word on it changes nothing.
        var older = done
        (older.version, older.state) = (done.version - 1, .working)
        await store.receive(.unsubscribeChanged(older))
        #expect(page.mail?.unsubscribe == done)
        // With none of their mail left there is nothing to answer.
        await page.act(.trash)
        await page.unsubscribe()
        #expect(server.requests.filter { $0.url?.path.hasSuffix("/unsubscribe") == true }.count == 1)
    }

    @Test func whatItCouldNotLoadIsSaidAndTriedAgain() async throws {
        let server = SampleServer(.many(3), bulk: true)
        let store = try await filledStore(server)
        let page = store.senderPage(bulk)
        server.failOnce(Self.counts, with: .noConnection)
        await page.load()
        #expect(page.failure != nil && page.mail == nil)
        #expect(store.problem == nil)
        await page.load()
        #expect(page.failure == nil && page.mail?.threads == 3 && page.threads.count == 3)

        // The server answering again is enough.
        let second = store.senderPage(bulk)
        server.failOnce(Self.threads, with: .error("internal", "Bad gateway", status: 502))
        await second.load()
        #expect(second.failure != nil && second.threads.isEmpty)
        await store.refresh()
        try await waitUntil("it has loaded") { second.mail?.threads == 3 && second.failure == nil }
    }

    @Test func whyTheNextOnesDidNotComeIsSaidAndTheyAreTriedAgain() async throws {
        let server = SampleServer(.many(120), bulk: true)
        let (store, page) = try await opened(server)
        server.failOnce(Self.threads, with: .error("internal", "Bad gateway", status: 502))
        await page.loadMore()
        #expect(page.moreFailure == "Bad gateway" && page.threads.count == 50 && page.hasMore)
        #expect(page.failure == nil && page.mail?.threads == 120)
        await page.loadMore()
        #expect(page.moreFailure == nil && page.threads.count == 100)

        // The server answering again is enough.
        server.failOnce(Self.threads, with: .noConnection)
        await page.loadMore()
        #expect(page.moreFailure != nil && page.threads.count == 100)
        await store.refresh()
        try await waitUntil("the rest has come") { page.threads.count == 120 && page.moreFailure == nil }
        // Loaded from the start, what failed after it is of no more interest.
        await page.load()
        server.failOnce(Self.threads, with: .noConnection)
        await page.loadMore()
        await page.load()
        #expect(page.moreFailure == nil && page.threads.count == 50)
    }

    /// Holds the page's next look at the copy back once it has read, until the gate opens.
    private func readsAndWaits(_ page: SenderPage, _ store: MailStore) async throws -> (early: Task<Bool, Never>, Gate)
    {
        let gate = Gate()
        var held = false
        page.haveRead = {
            guard !held else { return }
            held = true
            await gate.wait()
        }
        let early = Task { await store.reloadLists() }
        try await waitUntil("it has read") { held }
        return (early, gate)
    }

    @Test func aLookOvertakenByALaterOneChangesNothing() async throws {
        let (store, page) = try await opened(SampleServer(.many(3), bulk: true))
        let (early, gate) = try await readsAndWaits(page, store)
        await store.perform(.trash, on: ["many_1"])
        #expect(page.threads.map(\.id) == ["many_2", "many_3"] && page.mail?.threads == 2)
        await gate.open()
        _ = await early.value
        #expect(page.threads.map(\.id) == ["many_2", "many_3"] && page.mail?.threads == 2)
    }

    @Test func mailLoadedWhileItLooksAgainStays() async throws {
        let (store, page) = try await opened(SampleServer(.many(120), bulk: true))
        let (early, gate) = try await readsAndWaits(page, store)
        await page.loadMore()
        #expect(page.threads.count == 100)
        await gate.open()
        _ = await early.value
        #expect(page.threads.map(\.id) == SampleData.manyIDs(1...100) && page.mail?.threads == 120)
    }

    @Test func loadedAgainWhileItLooksItStillStartsOver() async throws {
        let (store, page) = try await opened(SampleServer(.many(120), bulk: true))
        await page.loadMore()
        let (early, gate) = try await readsAndWaits(page, store)
        await page.load()
        #expect(page.threads.count == 50)
        await gate.open()
        _ = await early.value
        #expect(page.threads.map(\.id) == SampleData.manyIDs(1...50) && page.hasMore && page.mail?.threads == 120)
    }

    @Test func afterARefreshItAsksAgain() async throws {
        let server = SampleServer(.many(200), bulk: true)
        let (store, page) = try await opened(server)
        // Done elsewhere while this device wasn't listening: none of it is in the page.
        for number in 101...200 { _ = server.change("many_\(number)") { $0.done = true } }
        await store.refresh()
        try await recounted(page, server)
        #expect(page.mail?.open == 100)
    }

    @Test func loadedAgainItStartsOver() async throws {
        let server = SampleServer(.many(120), bulk: true)
        let (_, page) = try await opened(server)
        await page.loadMore()
        // Gone for good without a word to this device.
        server.state.withLock { state in state.data.threads.removeAll { $0.id == "many_1" } }
        await page.load()
        #expect(page.threads.map(\.id) == SampleData.manyIDs(2...51) && page.hasMore && page.mail?.threads == 119)
        await page.loadMore()
        #expect(page.threads.map(\.id) == SampleData.manyIDs(2...101))
    }

    @Test func aPageNobodyHoldsFollowsNothing() async throws {
        let server = SampleServer(.many(3), bulk: true)
        let store = try await filledStore(server)
        weak var gone: SenderPage?
        do {
            let page = store.senderPage(bulk)
            await page.load()
            gone = page
        }
        #expect(gone == nil && store.senderPages.all.isEmpty)
    }

    @Test func theSampleHasPagesTooWithoutAServer() async throws {
        let store = try await MailStore.sample(.many(30), keepsActions: true)
        let page = store.senderPage(bulk)
        await page.load()
        #expect(page.mail?.threads == 30 && page.mail?.name == "Bulk Offers" && page.mail?.standing == .letIn)
        #expect(page.threads.count == 30 && !page.hasMore && page.mail?.messages == 30)
        #expect(page.mail?.firstAt == page.threads.last?.lastMessageAt)
        await page.act(.done)
        #expect(page.mail?.open == 0 && store.offers.isEmpty && store.lastAction?.count == 30)
        await store.undoLastAction()
        #expect(page.mail?.open == 30 && store.offers.count == 30)
        await page.block()
        #expect(page.mail?.standing == .blocked && store.offers.isEmpty)

        // Those the sample already has as blocked, and somebody new.
        let blocked = store.senderPage(SenderKey(inboxId: "inb_personal", address: "deals@brightbuy.example"))
        await blocked.load()
        #expect(blocked.mail?.standing == .blocked)
        let new = store.senderPage(SenderKey(inboxId: "inb_northwind", address: "tomas@brightfield.example"))
        await new.load()
        #expect(new.mail?.standing == .new && new.mail?.threads == 1)
        await new.letIn()
        #expect(new.mail?.standing == .letIn)

        // Counted as a server counts it: their own messages, not the answers to them.
        let dana = store.senderPage(SenderKey(inboxId: "inb_northwind", address: "dana@lumen.example"))
        await dana.load()
        let counted = SampleServer(.many(30), bulk: true).senderMail(dana.key)
        #expect(dana.mail?.messages == counted.messages && dana.mail?.threads == counted.threads)
        #expect(dana.mail?.lastAt == counted.lastAt)
    }
}
