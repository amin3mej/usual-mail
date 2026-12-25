import Foundation
import Testing

@testable import UsualMailKit

/// A store on a server whose AI writes answers.
@MainActor
func draftingStore(_ server: SampleServer) async throws -> MailStore {
    server.state.withLock { $0.drafting = true }
    return try await composingStore(server)
}

extension SampleServer {
    /// What the AI was asked, in order.
    var asks: [DraftAskInput] { state.withLock { $0.draftAsks } }

    func answers(with results: DraftAskResult...) {
        state.withLock { $0.draftAnswers += results }
    }
}

/// An answer written by the server's AI (docs/contract-drafting.md): when the composer offers it, what it is asked with,
/// where it goes, and the way back.
@MainActor
struct DraftingTests {
    private func written(_ model: ComposeModel) async throws {
        try await waitUntil("the AI answered") { !model.drafting.isWriting }
    }

    @Test func itReadsWhatCoreSendsAndWritesWhatCoreTakes() throws {
        let result = try MailJSON.decoder().decode(
            DraftAskResult.self,
            from: Data(
                #"{"text":"Hi Sam,\n\nThe [price]?","gaps":["[price]"],"check":["Check Friday."],"instead":["Say no"],"sentRead":4,"ai":"working"}"#
                    .utf8))
        #expect(result.text == "Hi Sam,\n\nThe [price]?" && result.gaps == ["[price]"] && result.sentRead == 4)
        #expect(result.check == ["Check Friday."] && result.instead == ["Say no"])
        #expect(result.ai == .working && result.detail == nil)
        #expect(
            try encodedJSON(DraftAskInput(threadId: "thr_1", messageId: "msg_1b", points: "yes", tz: "Europe/Berlin"))
                == json(#"{"threadId":"thr_1","messageId":"msg_1b","points":"yes","tz":"Europe/Berlin"}"#))
        #expect(try encodedJSON(DraftAskInput(threadId: "thr_1")) == json(#"{"threadId":"thr_1"}"#))
    }

    @Test func itIsOfferedForAnswersWhereTheAIWritesThem() async throws {
        let server = SampleServer()
        let store = try await draftingStore(server)
        #expect(store.draftsAnswers)
        #expect(await composer(.reply(threadId: "thr_7"), store).canDraft)
        #expect(await composer(.nudge(threadId: "thr_33"), store).canDraft)
        // Not for a mail that answers nothing.
        #expect(await !composer(.new(inboxId: "inb_harbor"), store).canDraft)
        #expect(await !composer(.forward(threadId: "thr_7"), store).canDraft)
        // Nor where the AI isn't set up; one that is paused says so when asked.
        store.aiStatus?.state = .notSetUp
        #expect(!store.draftsAnswers)
        store.aiStatus?.state = .paused
        #expect(store.draftsAnswers)
        store.aiStatus = nil
        #expect(!store.draftsAnswers)
        // Nor on a server before 0.4.0.
        let older = try await composingStore(SampleServer())
        let model = await composer(.reply(threadId: "thr_7"), older)
        #expect(!older.draftsAnswers && !model.canDraft)
        model.draftAnswer()
        #expect(!model.drafting.isWriting)
    }

    @Test func fromTheEmptyPageItWritesOneOfItsOwn() async throws {
        let server = SampleServer()
        server.answers(
            with: DraftAskResult(
                text: "Hi Lotte,\n\nFriday at [time] works.", gaps: ["[time]"], check: ["Check Friday."],
                instead: ["Ask for more time"], sentRead: 3))
        let model = await composer(.reply(threadId: "thr_7"), try await draftingStore(server))
        model.draftAnswer()
        #expect(model.drafting.isWriting)
        model.draftAnswer()  // once at a time
        try await written(model)
        #expect(
            server.asks == [
                DraftAskInput(threadId: "thr_7", messageId: "msg_7b", tz: TimeZone.current.identifier)
            ])
        #expect(model.body == "Hi Lotte,\n\nFriday at [time] works." && model.isAsDrafted)
        let answer = try #require(model.drafting.answer)
        #expect(answer.check == ["Check Friday."] && answer.instead == ["Ask for more time"] && answer.sentRead == 3)
        #expect(model.openGaps == ["[time]"])
        // Nothing went out, and it is kept like any words.
        #expect(await model.save())
        #expect(server.draftRequests == ["POST /v1/drafts/ask", "POST /v1/drafts"])
        // Filled in, the gap is closed and the words are the person's.
        model.body = model.body.replacingOccurrences(of: "[time]", with: "10:00")
        #expect(model.openGaps.isEmpty && !model.isAsDrafted && !model.canUndoDraft)
    }

    @Test func fromTypedWordsItWritesThoseOutAndUndoBringsThemBack() async throws {
        let server = SampleServer()
        let model = await composer(.reply(threadId: "thr_7"), try await draftingStore(server))
        model.body = " yes, but only from March\n"
        #expect(!model.canUndoDraft)
        model.draftAnswer()
        try await written(model)
        #expect(server.asks.last?.points == "yes, but only from March" && model.body == "Answer 1")
        // The words still the AI's: another answer, asked for with the same points.
        model.draftAnswer()
        try await written(model)
        #expect(server.asks.last?.points == "yes, but only from March" && model.body == "Answer 2")
        // One of the other answers it offered goes with them.
        model.draftAnswer(instead: "Say no")
        try await written(model)
        #expect(server.asks.last?.points == "yes, but only from March\nSay no" && model.body == "Answer 3")
        // Changed by the person, their version is what it writes out.
        model.body = "Answer 3, gladly"
        model.draftAnswer()
        try await written(model)
        #expect(server.asks.last?.points == "Answer 3, gladly" && model.body == "Answer 4")

        // Back a step at a time, not through what the person changed.
        #expect(model.canUndoDraft)
        model.undoDraft()
        #expect(model.body == "Answer 3, gladly" && !model.isAsDrafted && !model.canUndoDraft)
        model.undoDraft()
        #expect(model.body == "Answer 3, gladly")
        model.body = "Answer 3"
        #expect(model.isAsDrafted)
        model.undoDraft()
        model.undoDraft()
        #expect(model.body == "Answer 1" && model.drafting.answer?.points == "yes, but only from March")
        model.undoDraft()
        #expect(model.body == " yes, but only from March\n" && model.drafting.answer == nil && !model.canUndoDraft)
    }

    @Test func whatIsTypedMeanwhileStaysAndTheAnswerWaitsBesideIt() async throws {
        let server = SampleServer()
        let gate = server.hold("POST /v1/drafts/ask")
        let model = await composer(.reply(threadId: "thr_7"), try await draftingStore(server))
        model.draftAnswer()
        #expect(model.isBeingReplaced)
        model.body = "Thank y"
        #expect(model.drafting.isWriting && !model.isBeingReplaced)
        await gate.open()
        try await written(model)
        #expect(model.body == "Thank y" && model.drafting.ready?.text == "Answer 1" && model.drafting.answer == nil)
        model.body = "Thank you"
        model.useReadyAnswer()
        #expect(model.body == "Answer 1" && model.drafting.ready == nil && model.isAsDrafted)
        model.undoDraft()
        #expect(model.body == "Thank you")
        model.useReadyAnswer()
        #expect(model.body == "Thank you")
    }

    @Test func stoppedOrClosedItChangesNothing() async throws {
        let server = SampleServer()
        let gate = server.holdAnswer("POST /v1/drafts/ask")
        let store = try await draftingStore(server)
        let model = await composer(.reply(threadId: "thr_7"), store)
        model.draftAnswer()
        model.stopDrafting()
        #expect(!model.drafting.isWriting)
        let closed = await composer(.nudge(threadId: "thr_33"), store)
        closed.draftAnswer()
        #expect(await closed.close())
        #expect(closed.phase == .finished && !closed.drafting.isWriting)
        await gate.open()
        try await Task.sleep(for: .milliseconds(50))
        #expect(model.body.isEmpty && model.problem == nil && closed.body.isEmpty)
        #expect(!server.draftRequests.contains("POST /v1/drafts"))
    }

    @Test func sendingDoesntWaitForIt() async throws {
        let server = SampleServer()
        let gate = server.hold("POST /v1/drafts/ask")
        let model = await composer(.reply(threadId: "thr_7"), try await draftingStore(server))
        model.body = "Thank you"
        model.draftAnswer()
        #expect(await model.send())
        #expect(server.data.drafts.last?.body == "Thank you" && !model.drafting.isWriting)
        await gate.open()
    }

    /// ⌘Return in the moment the answer comes: it was for what stood there before.
    @Test func anAnswerDoesntGoOutUnread() async throws {
        let server = SampleServer()
        let time = HandClock()
        server.state.withLock { $0.drafting = true }
        let store = MailStore(client: server.client(), local: try await LocalStore.sample(), clock: { time.now })
        await store.refresh()
        await store.loadServerInfo()
        let model = await composer(.reply(threadId: "thr_7"), store)
        #expect(!model.canSend)  // an answer without a word
        #expect(await !model.send())
        model.draftAnswer()
        try await written(model)
        #expect(model.isAsDrafted && model.canSend)
        #expect(await !model.send())
        #expect(model.phase == .writing && !server.draftRequests.contains("POST /v1/drafts"))
        time.advance(by: 1)
        #expect(await model.send())
    }

    @Test func whyThereIsNoneIsSaidWhereOtherTroubleIs() async throws {
        let server = SampleServer()
        let store = try await draftingStore(server)
        let model = await composer(.reply(threadId: "thr_7"), store)
        server.answers(
            with: DraftAskResult(text: "", ai: .paused, detail: "The AI is paused."), DraftAskResult(text: ""))
        model.draftAnswer()
        try await written(model)
        #expect(model.body.isEmpty && model.problem == "The AI is paused.")
        // The next try starts afresh, and so does typing.
        model.draftAnswer()
        #expect(model.problem == nil)
        try await written(model)
        #expect(model.problem == ComposeModel.noDraft)
        model.body = "T"
        #expect(model.problem == nil)

        server.failOnce(
            "POST /v1/drafts/ask", with: .error("conflict", "A one-time code needs no answer.", status: 409))
        model.draftAnswer()
        try await written(model)
        #expect(model.problem == "A one-time code needs no answer." && model.body == "T")
        // More than the server takes isn't asked.
        let asked = server.asks.count
        model.body = String(repeating: "é", count: DraftAskInput.maxPoints + 1)
        model.draftAnswer()
        #expect(model.problem == ComposeModel.tooMuchToDraftFrom && server.asks.count == asked)
        model.body = String(repeating: "é", count: DraftAskInput.maxPoints)
        model.draftAnswer()
        try await written(model)
        #expect(server.asks.count == asked + 1)
    }

    @Test func aDraftOpenedAgainStillKnowsItsGaps() async throws {
        let server = SampleServer()
        let store = try await draftingStore(server)
        let first = await composer(.reply(threadId: "thr_7"), store)
        first.body = "It costs [price], see [1] and [our site](https://harborpine.example)."
        #expect(first.openGaps.isEmpty)  // the person's own brackets
        await first.close()
        let again = await composer(.reply(threadId: "thr_7"), store)
        #expect(again.draftId == first.draftId && again.openGaps == ["[price]"])
        again.body = "It costs 40 euros."
        #expect(again.openGaps.isEmpty)

        #expect(
            ComposeModel.gaps(in: "[first, second or third] by [day], [day]") == ["[first, second or third]", "[day]"])
        #expect(ComposeModel.gaps(in: "[x] done, [ ] not, [12], names[index], [a\nb], [ref]: x, [a][b]").isEmpty)
        #expect(ComposeModel.gaps(in: "[" + String(repeating: "a", count: 61) + "]").isEmpty)
    }

    @Test func everyoneElseOnTheMailIsAPressAway() async throws {
        var data = SampleData.bundled
        let index = try #require(data.messages.firstIndex { $0.id == "msg_7b" })
        let joost = Address(name: "Joost Bakker", email: "joost@bakkertax.example")
        let lea = Address(name: nil, email: "lea@lindenhof.example")
        data.messages[index].cc = [joost, lea]
        let store = try await makeStore(SampleServer(data), local: try await LocalStore.sample(data))
        await store.loadFromDisk()
        let model = await composer(.reply(threadId: "thr_7"), store)
        #expect(model.leavesOthersOut && model.cc.isEmpty)
        model.add(Address(name: nil, email: "Joost@bakkertax.example"), to: .bcc)
        model.answerEveryone()
        #expect(model.cc == [lea] && !model.leavesOthersOut)
        #expect(await !composer(.reply(threadId: "thr_7", all: true), store).leavesOthersOut)
        #expect(await !composer(.reply(threadId: "thr_16"), store).leavesOthersOut)
        #expect(await !composer(.forward(threadId: "thr_7"), store).leavesOthersOut)
    }

    @Test func openingTwiceOpensOnce() async throws {
        let server = SampleServer()
        let store = try await draftingStore(server)
        let model = ComposeModel(.reply(threadId: "thr_7"), store: store)
        async let one: Void = model.open()
        async let two: Void = model.open()
        _ = await (one, two)
        #expect(model.phase == .writing && model.original?.id == "msg_7b")
        model.body = "Thank you"
        await model.open()
        #expect(model.body == "Thank you")
    }
}
