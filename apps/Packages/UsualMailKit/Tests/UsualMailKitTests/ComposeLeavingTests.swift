import Foundation
import Testing

@testable import UsualMailKit

/// A mail on its way off the screen (`ComposeModel+Closing`): closed before the server answered, opened again meanwhile,
/// or thrown away as the app goes.
@MainActor
struct ComposeLeavingTests {
    let save = "POST /v1/drafts"

    private func store(_ server: SampleServer) async throws -> MailStore {
        let store = try await composingStore(server)
        await store.refresh()
        return store
    }

    // MARK: Closed with nothing in it

    /// A forward with files is saved as it opens.
    @Test func aForwardClosedBeforeItsFirstSaveIsAnsweredLeavesNothing() async throws {
        let server = SampleServer()
        let store = try await store(server)
        let before = server.data.drafts.count
        let listed = store.lists.drafts.count
        let gate = server.hold(save)
        let model = ComposeModel(.forward(threadId: "thr_7", messageId: "msg_7b"), store: store)
        let opening = Task { await model.open() }
        try await waitUntil("it is being saved") { model.saving != nil }
        #expect(model.phase == .writing && model.draftId == nil && !model.hasContent)
        #expect(await model.close())
        await gate.open()
        await opening.value
        await model.clearing?.value
        #expect(server.data.drafts.count == before && store.lists.drafts.count == listed)
        #expect(server.asked(save) == 1)
    }

    @Test func wordsTakenOutAgainBeforeTheirSaveIsAnsweredLeaveNothing() async throws {
        let server = SampleServer()
        let store = try await store(server)
        let before = server.data.drafts.count
        let gate = server.hold(save)
        let model = await composer(.reply(threadId: "thr_7"), store)
        model.body = "Hm"
        let saving = Task { await model.save() }
        try await waitUntil("it is being saved") { model.saving != nil }
        model.body = ""
        #expect(await model.close())
        await gate.open()
        _ = await saving.value
        await model.clearing?.value
        #expect(server.data.drafts.count == before)
    }

    /// Its window went while the mail it passes on was still being fetched.
    @Test func oneClosedWhileItOpensStaysClosed() async throws {
        let server = SampleServer()
        let store = try await makeStore(server, local: try LocalStore())
        let thread = "GET /v1/threads/thr_7"
        let gate = server.hold(thread)
        let model = ComposeModel(.forward(threadId: "thr_7", messageId: "msg_7b"), store: store)
        let opening = Task { await model.open() }
        try await waitUntil("the mail is asked for") { server.asked(thread) == 1 }
        #expect(await model.close())
        await gate.open()
        await opening.value
        #expect(model.phase == .finished && server.asked(save) == 0)
    }

    @Test func aDraftClosedWhileItOpensStaysClosed() async throws {
        let store = try await store(SampleServer())
        let model = ComposeModel(.draft("drf_1"), store: store)
        let opening = Task { await model.open() }
        while model.opening == nil { await Task.yield() }
        #expect(await model.close())
        await opening.value
        #expect(model.phase == .finished)
        #expect(await composer(.draft("drf_1"), store).phase == .writing)
    }

    // MARK: Opened again

    @Test func oneOpenedAgainWhileItClosesComesWithItsLastWords() async throws {
        let server = SampleServer()
        let store = try await store(server)
        let model = await composer(.draft("drf_1"), store)
        model.body += " More."
        let gate = server.hold(save)
        let closing = Task { await model.close() }
        try await waitUntil("it closes") { model.leaving != nil && model.saving != nil }
        let again = ComposeModel(store.composeTarget(for: try #require(server.draft("drf_1"))), store: store)
        let opening = Task { await again.open() }
        for _ in 0..<50 { await Task.yield() }
        #expect(again.phase == .loading)
        await gate.open()
        #expect(await closing.value)
        await opening.value
        #expect(again.phase == .writing && again.body.hasSuffix(" More."))
        again.body += " And more."
        #expect(await again.save())
        #expect(server.draft("drf_1")?.body.hasSuffix(" More. And more.") == true)
        #expect(server.data.drafts.count { $0.id == "drf_1" } == 1)
    }

    /// It couldn't be saved, so it stayed: that one is shown.
    @Test func oneThatCouldNotCloseIsStillTheOnlyOne() async throws {
        let server = SampleServer()
        let store = try await store(server)
        let model = await composer(.draft("drf_1"), store)
        model.body += " More."
        let gate = server.hold(save)
        server.failOnce(save, with: .error("internal", "Down for a moment", status: 500))
        let closing = Task { await model.close() }
        try await waitUntil("it closes") { model.leaving != nil && model.saving != nil }
        let again = ComposeModel(.draft("drf_1"), store: store)
        let opening = Task { await again.open() }
        for _ in 0..<50 { await Task.yield() }
        await gate.open()
        #expect(await !closing.value)
        await opening.value
        #expect(model.phase == .writing && again.phase == .gone(ComposeModel.openAlready))
    }

    @Test func anAnswerBegunAgainWhileItClosesGoesOnWithIt() async throws {
        let server = SampleServer()
        let store = try await store(server)
        let model = await composer(.reply(threadId: "thr_7"), store)
        model.body = "Half an answer"
        #expect(await model.save())
        model.body += ", and the rest"
        let gate = server.hold(save)
        let closing = Task { await model.close() }
        try await waitUntil("it closes") { model.leaving != nil && model.saving != nil }
        let again = ComposeModel(.reply(threadId: "thr_7"), store: store)
        let opening = Task { await again.open() }
        for _ in 0..<50 { await Task.yield() }
        #expect(again.phase == .loading)
        await gate.open()
        #expect(await closing.value)
        await opening.value
        #expect(again.phase == .writing && again.body == "Half an answer, and the rest")
        #expect(again.draftId == model.draftId)
    }

    // MARK: Thrown away

    @Test func oneThrownAwayAsTheAppGoesStaysAway() async throws {
        let server = SampleServer()
        let store = try await store(server)
        let model = await composer(.draft("drf_1"), store)
        model.body = "Words nobody wants."
        let answer = server.holdAnswer("DELETE /v1/drafts/drf_1")
        let going = Task { await model.discard() }
        try await waitUntil("it is gone there") { server.draft("drf_1") == nil }
        #expect(store.unsavedMail == nil)
        let settling = Task { await store.saveOpenMail() }
        for _ in 0..<50 { await Task.yield() }
        await answer.open()
        #expect(await settling.value)
        #expect(await going.value)
        #expect(model.phase == .finished)
        #expect(!server.data.drafts.contains { $0.body == "Words nobody wants." })
    }

    /// The server couldn't be asked, so it is still there, and what was written on it is kept after all.
    @Test func oneThatCouldNotBeThrownAwayIsKeptAsTheAppGoes() async throws {
        let server = SampleServer()
        let store = try await store(server)
        let model = await composer(.draft("drf_1"), store)
        model.body = "Words after all."
        let gate = server.hold("DELETE /v1/drafts/drf_1")
        server.failOnce("DELETE /v1/drafts/drf_1", with: .error("internal", "Down for a moment", status: 500))
        let going = Task { await model.discard() }
        try await waitUntil("it is being thrown away") { server.asked("DELETE /v1/drafts/drf_1") == 1 }
        let settling = Task { await store.saveOpenMail() }
        await gate.open()
        #expect(await !going.value)
        #expect(await settling.value)
        #expect(model.phase == .writing && server.draft("drf_1")?.body == "Words after all.")
        #expect(store.unsavedMail == nil && !model.isThrownAway)
    }

    // MARK: Taken back

    /// Send got no answer, the event came later, and Undo in the strip took the mail back.
    @Test func aMailTakenBackInTheStripIsWrittenOnAgain() async throws {
        let server = SampleServer()
        let store = try await store(server)
        let model = await composer(.draft("drf_1"), store)
        server.loseAnswer("POST /v1/drafts/drf_1/send", .timedOut)
        #expect(await !model.send())
        await store.receive(.draftChanged(try #require(server.draft("drf_1"))))
        #expect(model.phase == .gone(ComposeModel.onItsWay))
        #expect(await store.takeBack(draftID: "drf_1") != nil)
        await store.receive(.draftChanged(try #require(server.draft("drf_1"))))
        #expect(model.phase == .writing && model.body == server.draft("drf_1")?.body)
        // The draft has one composer still.
        let next = await composer(.draft("drf_1"), store)
        #expect(next.phase == .gone(ComposeModel.openAlready))
    }
}
