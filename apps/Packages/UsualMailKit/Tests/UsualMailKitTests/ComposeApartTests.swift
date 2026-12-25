import Foundation
import Testing

@testable import UsualMailKit

/// What is written in two places at once (`ComposeModel+Saving`): a save never goes over words that haven't shown here.
/// What stands here is kept beside them, as a draft of its own, and nothing is lost on either side.
@MainActor
struct ComposeApartTests {
    let phone = Doer.person(deviceId: "dev_phone")
    let save = "POST /v1/drafts"

    private func opened(_ target: ComposeTarget = .draft("drf_1")) async throws -> (
        SampleServer, MailStore, ComposeModel
    ) {
        let server = SampleServer()
        let store = try await composingStore(server)
        await store.refresh()
        return (server, store, await composer(target, store))
    }

    // MARK: Saving

    @Test func newerWordsOfAnotherDeviceStayAndTheseAreKeptBesideThem() async throws {
        let (server, store, model) = try await opened()
        // The phone went on with it while this Mac slept.
        _ = server.changeDraft("drf_1", by: phone) { $0.body = "The whole answer, written on the train." }
        model.body = "An older start."
        #expect(await model.save())
        #expect(server.draft("drf_1")?.body == "The whole answer, written on the train.")
        let own = try #require(model.draftId)
        #expect(own != "drf_1" && server.draft(own)?.body == "An older start.")
        #expect(server.draft(own)?.threadId == "thr_1" && model.phase == .writing)
        #expect(model.note == ComposeModel.parted(.changed, withoutFiles: false))
        #expect(Set(store.lists.drafts.map(\.id)).isSuperset(of: [own]))
        // From here on it is an ordinary draft.
        model.body = "An older start, finished."
        #expect(await model.save())
        #expect(model.draftId == own && server.draft(own)?.body == "An older start, finished.")
    }

    @Test func aSaveWhoseAnswerGotLostIsGoneOnWith() async throws {
        let (server, _, model) = try await opened()
        server.loseAnswer(save)
        model.body = "First words."
        #expect(await !model.save())
        #expect(server.draft("drf_1")?.body == "First words.")
        model.body = "First words, and more."
        #expect(await model.save())
        #expect(model.draftId == "drf_1" && model.note == nil)
        #expect(server.draft("drf_1")?.body == "First words, and more.")
        #expect(server.data.drafts.count == SampleData.bundled.drafts.count)
    }

    @Test func theFirstSaveToo() async throws {
        let (server, _, model) = try await opened(.reply(threadId: "thr_7"))
        server.loseAnswer(save, times: 2)
        model.body = "Thank"
        #expect(await !model.save())
        model.body = "Thank you"
        // Found again, and lost again.
        #expect(await !model.save())
        model.body = "Thank you!"
        #expect(await model.save())
        let made = server.data.drafts.filter { $0.inReplyToMessageId == "msg_7b" && $0.state == .draft }
        #expect(made.map(\.body) == ["Thank you!"] && made.first?.id == model.draftId)
        #expect(model.note == nil)
    }

    @Test func aDraftThatSaysTheSameElsewhereIsntTakenForIt() async throws {
        let (server, store, model) = try await opened(.reply(threadId: "thr_7"))
        // Their answer to everyone, open beside it, begins alike.
        let other = await composer(.reply(threadId: "thr_7", all: true), store)
        other.setPeople(model.to, in: .to)
        other.setPeople([], in: .cc)
        other.body = "Thank you"
        #expect(await other.save())
        server.failOnce(save, with: .raw("Bad gateway", status: 502))
        model.body = "Thank you"
        #expect(await !model.save())
        #expect(await model.save())
        #expect(model.draftId != other.draftId)
    }

    @Test func aFileTakenOffAForwardedMailStaysOff() async throws {
        let (server, _, model) = try await opened(.forward(threadId: "thr_7", messageId: "msg_7b"))
        let files = model.files
        #expect(!files.isEmpty)
        await model.remove(files[0])
        #expect(model.files == Array(files.dropFirst()))
        server.state.withLock { $0.data.drafts.removeAll { $0.id == model.draftId } }
        model.body = "Have a look."
        #expect(await model.save())
        #expect(model.files.map(\.name) == files.dropFirst().map(\.name))
        let kept = try #require(model.draftId.flatMap(server.draft))
        #expect(kept.files?.map(\.filename) == files.dropFirst().map(\.name))
    }

    @Test func aFileAddedDoesntHideWhatChangedMeanwhile() async throws {
        let (server, _, model) = try await opened()
        _ = server.changeDraft("drf_1", by: phone) { $0.body = "Written on the phone." }
        model.add([NewFile(name: "One.pdf", data: Data("one".utf8))])
        try await waitUntil("the file is up") { !model.isAddingFiles && model.body == "Written on the phone." }
        #expect(model.files.map(\.name) == ["One.pdf"] && !model.needsSaving)
        model.body += " And here."
        #expect(await model.save())
        #expect(model.draftId == "drf_1" && server.draft("drf_1")?.body == "Written on the phone. And here.")
    }

    // MARK: Leaving

    @Test func anEmptiedOlderCopyDoesntTakeTheNewerWordsAlong() async throws {
        let (server, _, model) = try await opened()
        _ = server.changeDraft("drf_1", by: phone) { $0.body = "The whole answer." }
        for field in ComposeModel.Field.allCases { model.setPeople([], in: field) }
        model.subject = ""
        model.body = ""
        #expect(await model.close())
        await model.clearing?.value
        #expect(server.draft("drf_1")?.body == "The whole answer.")
    }

    @Test func closingAnEmptiedOneWaitsForNobody() async throws {
        let (server, _, model) = try await opened(.new(inboxId: "inb_harbor"))
        model.subject = "Beans"
        await model.save()
        let id = try #require(model.draftId)
        let gate = server.hold("GET /v1/drafts/\(id)")
        model.subject = ""
        #expect(await model.close() && model.phase == .finished)
        #expect(server.draft(id) != nil)
        await gate.open()
        await model.clearing?.value
        #expect(server.draft(id) == nil)
    }

    @Test func throwingAwayAnOlderCopyShowsTheNewerFirst() async throws {
        let (server, _, model) = try await opened()
        _ = server.changeDraft("drf_1", by: phone) { $0.body = "The whole answer." }
        #expect(await !model.discard())
        #expect(model.phase == .writing && model.body == "The whole answer.")
        #expect(model.problem == ComposeModel.changedNotThrownAway)
        #expect(await model.discard())
        #expect(server.draft("drf_1") == nil && model.phase == .finished)
    }

    @Test func throwingAwayOneThatWasSentSaysSo() async throws {
        let (server, _, model) = try await opened()
        _ = server.letGo("drf_1")
        #expect(await !model.discard())
        #expect(model.phase == .gone(ComposeModel.alreadySent))
    }

    @Test func throwingAwayOnePlannedElsewhereKeepsThePlan() async throws {
        let (server, _, model) = try await opened()
        let soon = server.data.now.addingTimeInterval(3_600)
        _ = server.changeDraft("drf_1", by: phone) {
            $0.state = .queued
            $0.sendAt = soon
        }
        #expect(await !model.discard())
        #expect(model.phase == .planned(soon) && server.draft("drf_1")?.state == .queued)
        // Seen to be planned, it can be thrown away.
        #expect(await model.discard())
        #expect(server.draft("drf_1") == nil)
    }

    // MARK: Two composers

    @Test func aDraftOpenInOneComposerIsntOpenedInASecond() async throws {
        let (_, store, first) = try await opened(.reply(threadId: "thr_7"))
        first.body = "Thank you"
        await first.save()
        let id = try #require(first.draftId)
        let second = await composer(.draft(id), store)
        #expect(second.phase == .elsewhere(.reply(threadId: "thr_7")) && second.draftId == nil)
        // The same the other way round.
        await first.close()
        let draft = await composer(.draft(id), store)
        #expect(draft.phase == .writing)
        let reply = await composer(.reply(threadId: "thr_7"), store)
        #expect(reply.phase == .elsewhere(.draft(id)))
        // Two for one target can't be told apart.
        let twin = await composer(.draft(id), store)
        #expect(twin.phase == .gone(ComposeModel.openAlready))
    }

    // MARK: The app goes

    @Test func aMailBeingSentIsFinishedBeforeTheAppGoes() async throws {
        let (server, store, model) = try await opened()
        #expect(store.unsavedMail == nil)
        let upload = server.hold("POST /v1/drafts/drf_1/files")
        model.add([NewFile(name: "One.pdf", data: Data("one".utf8))])
        #expect(store.unsavedMail == .files)
        model.subject += "!"
        #expect(store.unsavedMail == .words)
        let sending = Task { await model.send() }
        try await waitUntil("it is being sent") { model.phase == .sending }
        #expect(store.unsavedMail == .unsent)
        let leaving = Task { await store.saveOpenMail() }
        for _ in 0..<50 { await Task.yield() }
        #expect(server.draft("drf_1")?.state == .draft)
        await upload.open()
        #expect(await leaving.value)
        #expect(await sending.value)
        #expect(store.unsavedMail == nil)
        let went = try #require(server.draft("drf_1"))
        #expect(went.state == .queued && went.files?.map(\.filename) == ["One.pdf"])
    }

    @Test func oneThatDidntGoIsSaid() async throws {
        let (server, store, model) = try await opened()
        let gate = server.hold("POST /v1/drafts/drf_1/send")
        server.failOnce("POST /v1/drafts/drf_1/send", with: .noConnection)
        let sending = Task { await model.send() }
        try await waitUntil("it is being sent") { model.phase == .sending }
        let leaving = Task { await store.saveOpenMail() }
        for _ in 0..<50 { await Task.yield() }
        await gate.open()
        #expect(await !leaving.value)
        #expect(await !sending.value)
        #expect(store.unsavedMail == nil && model.phase == .writing)
    }

    @Test func oneSlowMailDoesntHoldUpTheOthers() async throws {
        let (server, store, slow) = try await opened()
        let quick = await composer(.new(inboxId: "inb_harbor"), store)
        let gate = server.hold("POST /v1/drafts/drf_1/files")
        slow.add([NewFile(name: "One.pdf", data: Data("one".utf8))])
        quick.subject = "Beans"
        var left = false
        let leaving = Task {
            defer { left = true }
            return await store.saveOpenMail()
        }
        try await waitUntil("the other is saved") { quick.saved == .saved }
        // The app doesn't go before the file is there.
        for _ in 0..<50 { await Task.yield() }
        #expect(slow.isAddingFiles && !left)
        await gate.open()
        #expect(await leaving.value)
        #expect(server.draft("drf_1")?.files?.map(\.filename) == ["One.pdf"])
    }
}
