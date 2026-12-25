import Foundation
import Testing

@testable import UsualMailKit

/// Answering one by one (docs/contract-drafting.md): through the mails that wait in order, each with the AI's answer in
/// it; what sending, skipping, "No reply needed" and going back do; and what is kept.
@MainActor
struct ReplySessionTests {
    /// Reply later's (thr_7), then two more the person owes an answer (thr_1, thr_2) before the sample's own (thr_16).
    private let items = [
        ReplySession.Item(threadId: "thr_7", owed: false), ReplySession.Item(threadId: "thr_1", owed: true),
        ReplySession.Item(threadId: "thr_2", owed: true), ReplySession.Item(threadId: "thr_16", owed: true),
    ]

    private var data: SampleData {
        var data = SampleData.bundled
        for index in data.threads.indices where ["thr_1", "thr_2"].contains(data.threads[index].id) {
            data.threads[index].answerOwedBy = .you
        }
        return data
    }

    private func started(
        _ server: SampleServer, drafting: Bool = true, heard: Bool = true, change: (MailStore) -> Void = { _ in }
    ) async throws -> ReplySession {
        server.state.withLock { $0.drafting = drafting }
        let store = try await makeStore(server, local: try await LocalStore.sample(server.data))
        await store.loadFromDisk()
        if heard { await store.loadServerInfo() }
        change(store)
        let session = ReplySession(items, store: store)
        session.makeComposer = { target, store in
            let model = ComposeModel(target, store: store)
            model.saveDelay = .seconds(60)
            return model
        }
        session.start()
        return session
    }

    /// Waits for the mail that shows to be ready, with the AI's answer when it is asked, and has it read.
    private func ready(_ session: ReplySession, _ thread: String, answered: Bool = true) async throws {
        try await waitUntil("\(thread) shows") {
            session.item?.threadId == thread && session.composer?.phase == .writing
                && (!answered || session.composer?.isAsDrafted == true)
        }
        session.composer?.cameUp = nil
    }

    private func thread(_ session: ReplySession, _ id: String) -> MailThread? { session.store.lists.thread(id: id) }

    /// The mails the AI was asked about, once per ask. Two asked at once arrive in either order.
    private func asked(_ server: SampleServer) -> [String] { server.asks.map(\.threadId).sorted() }

    @Test func eachMailHasItsAnswerAndTheNextOnesIsWrittenAhead() async throws {
        let server = SampleServer(data)
        let session = try await started(server)
        try await ready(session, "thr_7")
        #expect(session.place == 0 && !session.hasPrevious && session.leftCount == 4)
        try await waitUntil("the next one's is written too") { server.asks.count == 2 }
        #expect(asked(server) == ["thr_1", "thr_7"])  // one ahead, no more
        await session.next()
        #expect(session.item?.threadId == "thr_1" && session.hasPrevious)
        try await ready(session, "thr_1")
        #expect(session.composer?.body == server.drafted("thr_1") && session.composer?.original?.id == "msg_1b")
        #expect(server.drafted("thr_1") != server.drafted("thr_7"))
        try await waitUntil("the one after") { server.asks.count == 3 }
        #expect(asked(server) == ["thr_1", "thr_2", "thr_7"])
        // Nobody has seen these words yet, so none of them is kept.
        #expect(!server.draftRequests.contains("POST /v1/drafts"))
        #expect(session.composer?.hasContent == false && session.store.unsavedMail == nil)
        #expect(await session.close())
        #expect(!server.draftRequests.contains("POST /v1/drafts"))
    }

    /// Opened right after the app, before the server said what it does.
    @Test func aSessionOpenedFirstHasItsAnswerToo() async throws {
        let server = SampleServer(data)
        let info = server.holdAnswer("GET /v1/info")
        let session = try await started(server, heard: false)
        try await waitUntil("its mail shows") { session.composer?.phase == .writing }
        #expect(server.asks.isEmpty)
        await info.open()
        try await ready(session, "thr_7")
    }

    @Test func sendingGoesOnToTheNextAndTheLastEndsIt() async throws {
        let server = SampleServer(data)
        let session = try await started(server)
        try await ready(session, "thr_7")
        await session.send()
        #expect(session.sentCount == 1 && session.item?.threadId == "thr_1")
        let sent = try #require(server.data.drafts.last { $0.threadId == "thr_7" })
        #expect(sent.body == server.drafted("thr_7") && sent.state == .queued)
        #expect(session.store.shownOutgoing?.id == sent.id)
        // It still stands on its list while the server holds the answer, and isn't offered again.
        #expect(thread(session, "thr_7")?.stack == .replyLater && !session.hasPrevious && session.leftCount == 3)

        await session.next()
        await session.next()
        try await ready(session, "thr_16")
        // One that can't be sent stays, and says why.
        server.failOnce(
            "POST /v1/drafts", with: .error("internal", "The server had a problem", status: 500))
        await session.send()
        #expect(session.item?.threadId == "thr_16" && session.composer?.problem == "The server had a problem")
        await session.send(at: server.data.now.addingTimeInterval(3_600))
        #expect(session.item == nil && session.composer == nil && session.place == 4)
        #expect(session.sentCount == 2 && session.leftCount == 2)
        // From the end, back to the last one skipped.
        #expect(session.hasPrevious)
        await session.previous()
        #expect(session.item?.threadId == "thr_2")
    }

    /// The sample has no server to send with, and says so at the first press, however soon it comes.
    @Test func theSampleSaysItCantSend() async throws {
        let store = try await MailStore.sample()
        let session = ReplySession([items[0]], store: store)
        session.start()
        try await waitUntil("the mail is there") { session.composer?.phase == .writing }
        session.composer?.body = "Sounds good."
        await session.send()
        #expect(session.item?.threadId == "thr_7" && session.composer?.problem == Onboarding.Sample.noSending)
    }

    /// ⌘Return pressed twice, or once more while the answer goes: the second press isn't about the mail that comes up.
    @Test func aSecondPressDoesntSendTheNextMail() async throws {
        let server = SampleServer(data)
        let time = HandClock()
        let store = MailStore(
            client: server.client(), local: try await LocalStore.sample(server.data), clock: { time.now })
        server.state.withLock { $0.drafting = true }
        await store.loadFromDisk()
        await store.loadServerInfo()
        let session = ReplySession(items, store: store)
        session.start()
        try await waitUntil("both have their answer") {
            session.composer?.isAsDrafted == true && server.asks.count == 2
        }
        // Not before anybody could have read it.
        await session.send()
        #expect(session.item?.threadId == "thr_7" && session.sentCount == 0)
        time.advance(by: 1)
        await session.send()
        #expect(session.item?.threadId == "thr_1" && session.sentCount == 1)
        try await waitUntil("its answer is there") { session.composer?.isAsDrafted == true }
        time.advance(by: 0.9)
        await session.send()
        #expect(session.item?.threadId == "thr_1" && session.sentCount == 1 && session.composer?.problem == nil)
        // Nor a key held down, however long: not before it was let go.
        for _ in 0..<20 {
            time.advance(by: 0.1)
            await session.send()
        }
        #expect(session.item?.threadId == "thr_1" && session.sentCount == 1)
        time.advance(by: 0.3)
        await session.send()
        #expect(session.item?.threadId == "thr_2" && session.sentCount == 2)
    }

    @Test func aSkippedMailComesBackAsItWas() async throws {
        let server = SampleServer(data)
        let session = try await started(server)
        try await ready(session, "thr_7")
        let first = try #require(session.composer)
        first.undoDraft()
        first.body = "Thank you, Lotte"
        await session.next()
        // What the person wrote is on the server, a draft like any other.
        #expect(server.data.drafts.contains { $0.threadId == "thr_7" && $0.body == "Thank you, Lotte" })
        #expect(session.item?.threadId == "thr_1")
        await session.previous()
        #expect(session.item?.threadId == "thr_7" && session.composer === first)
        // Emptied, it stays empty: the AI is asked once for each.
        first.body = ""
        await session.next()
        await session.previous()
        try await waitUntil("the ones ahead are written") { server.asks.count == 3 }
        #expect(first.body.isEmpty && asked(server) == ["thr_1", "thr_2", "thr_7"])
        // Back from the first there is nothing.
        await session.previous()
        #expect(session.item?.threadId == "thr_7")
    }

    @Test func whatCantBeSavedStays() async throws {
        let server = SampleServer(data)
        let session = try await started(server)
        try await ready(session, "thr_7")
        session.composer?.body = "Thank you"
        server.failOnce("POST /v1/drafts", with: .error("internal", "The server had a problem", status: 500))
        await session.next()
        #expect(session.item?.threadId == "thr_7" && session.composer?.saved == .failed("The server had a problem"))
        server.failOnce("POST /v1/drafts", with: .error("internal", "The server had a problem", status: 500))
        #expect(await !session.close())
        #expect(session.composer?.phase == .writing)
        await session.next()
        #expect(session.item?.threadId == "thr_1")
        #expect(await session.close())
    }

    @Test func onesThatNeedNoAnswerLeaveTheirListAndUndoBringsThemBack() async throws {
        let server = SampleServer(data)
        let session = try await started(server)
        await session.settle()  // one the person put there: done
        #expect(session.item?.threadId == "thr_1")
        try await waitUntil("it is done") { server.thread("thr_7")?.done == true }
        await session.settle()  // one they owe: no reply needed
        #expect(session.item?.threadId == "thr_2")
        try await waitUntil("it is settled") { session.store.lastAction?.action == .noAnswer }
        #expect(server.thread("thr_1")?.answerOwedBy == nil && server.thread("thr_1")?.done == false)
        #expect(session.returned == nil && !session.hasPrevious && session.sentCount == 0)

        await session.store.undoLastAction()
        try await waitUntil("it waits again") { session.returned != nil }
        #expect(session.returned?.threadId == "thr_1")
        await session.showReturned()
        #expect(session.item?.threadId == "thr_1" && session.returned == nil)
        // The others are where they were.
        await session.next()
        #expect(session.item?.threadId == "thr_2")
    }

    @Test func anAnswerTakenBackOpensHereAgain() async throws {
        let server = SampleServer(data)
        let session = try await started(server)
        try await ready(session, "thr_7")
        await session.send()
        try await ready(session, "thr_1")
        session.composer?.body = "Thanks, Dana"
        let id = try #require(session.store.shownOutgoing?.id)
        let draft = try #require(await session.store.takeBack(draftID: id))
        #expect(await session.take(session.store.composeTarget(for: draft)))
        try await ready(session, "thr_7", answered: false)
        #expect(session.composer?.draftId == id && session.composer?.body == server.drafted("thr_7"))
        #expect(session.sentCount == 0)
        // What was being written meanwhile is a draft, and the next one again.
        #expect(server.data.drafts.contains { $0.threadId == "thr_1" && $0.body == "Thanks, Dana" })
        await session.send()
        #expect(session.item?.threadId == "thr_1" && session.composer?.body == "Thanks, Dana")
        #expect(session.sentCount == 1)
        #expect(await !session.take(.draft("drf_1")))  // not from here
    }

    @Test func mailAnsweredElsewhereMeanwhileIsPassedOver() async throws {
        let server = SampleServer(data)
        let session = try await started(server)
        #expect(session.item?.threadId == "thr_7")
        await session.store.receive(.threadChanged(server.change("thr_1") { $0.answerOwedBy = nil }))
        await session.store.receive(
            .threadChanged(
                server.change("thr_2") {
                    $0.answerOwedBy = nil
                    $0.stack = .replyLater
                }))
        await session.next()
        #expect(session.item?.threadId == "thr_2")  // it still waits, on the other list
        #expect(session.leftCount == 3)
        // Thrown away on the phone, it doesn't come any more.
        await session.store.receive(.threadChanged(server.change("thr_16") { $0.trashed = true }))
        await session.next()
        #expect(session.item == nil && session.leftCount == 2)
        // None left at all: it is over before it starts.
        let empty = ReplySession([ReplySession.Item(threadId: "thr_33", owed: true)], store: session.store)
        empty.start()
        #expect(empty.composer == nil && empty.place == 1 && empty.leftCount == 0)
    }

    @Test func theAIIsntAskedWhereItCantWrite() async throws {
        for state in [AiState.paused, .keyRefused, .outOfCredit, .modelNotFound, .notSetUp] {
            let server = SampleServer(data)
            let session = try await started(server) { $0.aiStatus?.state = state }
            try await ready(session, "thr_7", answered: false)
            await session.next()
            try await ready(session, "thr_1", answered: false)
            #expect(server.asks.isEmpty && session.composer?.problem == nil, "\(state)")
        }
        // Trouble that usually passes is no reason not to ask, and an older server has none to ask.
        let server = SampleServer(data)
        let session = try await started(server) { $0.aiStatus?.state = .unavailable }
        try await ready(session, "thr_7")
        let older = SampleServer(data)
        let plain = try await started(older, drafting: false)
        try await ready(plain, "thr_7", answered: false)
        #expect(older.asks.isEmpty)
    }

    @Test func theirOwnUnfinishedAnswerGoesOn() async throws {
        let server = SampleServer(data)
        server.state.withLock { $0.drafting = true }
        let store = try await makeStore(server, local: try await LocalStore.sample(server.data))
        await store.loadFromDisk()
        await store.loadServerInfo()
        let before = await composer(.reply(threadId: "thr_7"), store)
        before.body = "Thank you"
        await before.close()
        let session = ReplySession(items, store: store)
        session.start()
        session.start()
        try await ready(session, "thr_7", answered: false)
        try await waitUntil("the next one's is written") { server.asks.count == 1 }
        #expect(session.composer?.body == "Thank you" && server.asks.map(\.threadId) == ["thr_1"])
        #expect(session.composer?.draftId == before.draftId)
        // It is being written here, whichever way it is asked for: it shows here, and nowhere else.
        let own = try #require(before.draftId)
        await session.next()
        #expect(session.item?.threadId == "thr_1")
        #expect(await session.take(.draft(own)))
        #expect(session.item?.threadId == "thr_7")
        #expect(await session.take(.reply(threadId: "thr_1")))
        #expect(session.item?.threadId == "thr_1")
        // Not another mail, nor another kind of answer to this one.
        for other in [ComposeTarget.draft("drf_1"), .reply(threadId: "thr_33"), .forward(threadId: "thr_1")] {
            #expect(await !session.take(other))
        }
        #expect(session.item?.threadId == "thr_1")
        _ = await session.close()
        #expect(await !session.take(.reply(threadId: "thr_7")))
    }

    @Test func withItsWindowGoneNothingElseShows() async throws {
        let server = SampleServer(data)
        let session = try await started(server)
        try await ready(session, "thr_7")
        try await waitUntil("the next one's is written") { server.asks.count == 2 }
        await session.next()
        try await ready(session, "thr_1")
        try await waitUntil("the one after") { server.asks.count == 3 }
        let last = try #require(session.composer)
        last.body = "Thanks, Dana"
        let gate = server.hold("POST /v1/drafts")
        async let send: Void = session.send()
        try await waitUntil("it is on its way") { last.phase == .sending }
        // The one that showed is still the caller's to finish; the others are over.
        #expect(await session.end() === last)
        #expect(!session.store.composers.all.contains { $0 !== last })
        await gate.open()
        await send
        #expect(last.phase == .finished && session.item?.threadId == "thr_1" && server.asks.count == 3)
        #expect(server.data.drafts.contains { $0.threadId == "thr_1" && $0.state == .queued })
        await session.next()
        #expect(session.item?.threadId == "thr_1")
    }

    @Test func itStaysWhereItIsWhileAnAnswerGoesOut() async throws {
        let server = SampleServer(data)
        let session = try await started(server)
        try await ready(session, "thr_7")
        let gate = server.hold("POST /v1/drafts")
        async let send: Void = session.send()
        try await waitUntil("it is on its way") { session.composer?.phase == .sending }
        await session.next()
        #expect(session.item?.threadId == "thr_7")
        #expect(await !session.close())
        await gate.open()
        await send
        #expect(session.item?.threadId == "thr_1" && session.sentCount == 1)
    }

    @Test func aMailShownHereIsRead() async throws {
        let server = SampleServer(data)
        _ = server.change("thr_7") { $0.unread = true }
        _ = server.change("thr_1") { $0.unread = true }
        let session = try await started(server)
        try await waitUntil("it is read") { server.thread("thr_7")?.unread == false }
        // Not the one that only gets ready.
        #expect(server.thread("thr_1")?.unread == true)
        #expect(session.store.lastAction == nil)
    }
}
