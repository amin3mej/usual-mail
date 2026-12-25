import Foundation
import Testing

@testable import UsualMailKit

/// Files put on a draft, or taken off it, by an agent or another device while it is being written on here
/// (`ComposeModel.noticeFiles`): the mail goes with the files that stood on the screen.
@MainActor
struct ComposeOthersFilesTests {
    let claude = Doer.agent(agentId: "dev_agent_1", name: "Claude Code")
    let phone = Doer.person(deviceId: "dev_phone")
    let zip = DraftFile(id: "dfl_9", filename: "all.zip", mimeType: "application/zip", size: 10)
    let upload = "POST /v1/drafts/drf_1/files"

    private func opened(_ server: SampleServer, _ time: HandClock = HandClock()) async throws -> (
        MailStore, ComposeModel
    ) {
        let store = MailStore(client: server.client(), local: try await LocalStore.sample(), clock: { time.now })
        await store.refresh()
        await store.loadServerInfo()
        return (store, await composer(.draft("drf_1"), store))
    }

    private func names(_ server: SampleServer) -> [String] { (server.draft("drf_1")?.files ?? []).map(\.filename) }

    @Test(arguments: [true, false]) func oneAddedWhileThePersonTypesIsShownBeforeItGoes(_ heard: Bool) async throws {
        let server = SampleServer()
        let time = HandClock()
        let (store, model) = try await opened(server, time)
        model.body += " One more word."
        let changed = server.changeDraft("drf_1", by: claude) { $0.files = [zip] }
        if heard { await store.receive(.draftChanged(changed)) }
        time.advance(by: 60)
        #expect(model.files.isEmpty)
        #expect(await !model.send())
        #expect(model.phase == .writing && model.files.map(\.name) == ["all.zip"])
        #expect(model.problem == ComposeModel.filesChanged)
        #expect(server.draft("drf_1")?.state == .draft)
        // Their words stay as they are.
        #expect(server.draft("drf_1")?.body.hasSuffix(" One more word.") == true)
        // Nor does a second press go through before anybody could have looked.
        #expect(await !model.send())
        #expect(server.draft("drf_1")?.state == .draft)
        time.advance(by: ComposeModel.justReplaced)
        #expect(await model.send())
        #expect(server.draft("drf_1")?.state == .queued && names(server) == ["all.zip"])
    }

    @Test func oneTakenOffMeanwhileIsMissedBeforeItGoes() async throws {
        let server = SampleServer()
        _ = server.changeDraft("drf_1", by: phone) { $0.files = [zip] }
        let (_, model) = try await opened(server)
        #expect(model.files.map(\.name) == ["all.zip"])
        model.body += " One more word."
        _ = server.changeDraft("drf_1", by: phone) { $0.files = [] }
        #expect(await !model.send())
        #expect(model.files.isEmpty && model.problem == ComposeModel.filesChanged)
        #expect(server.draft("drf_1")?.state == .draft)
    }

    /// The save finds a newer draft, as the file is there and its answer isn't yet.
    @Test func aFileOfItsOwnOnItsWayIsNoNews() async throws {
        let server = SampleServer()
        let (_, model) = try await opened(server)
        let answer = server.holdAnswer(upload)
        model.add([NewFile(name: "Offer.pdf", data: Data(repeating: 7, count: 12))])
        try await waitUntil("the file is there") { names(server) == ["Offer.pdf"] }
        model.body += " One more word."
        #expect(await model.save())
        #expect(model.problem == nil)
        await answer.open()
        try await waitUntil("and heard of") { !model.isAddingFiles }
        #expect(model.files.map(\.name) == ["Offer.pdf"] && model.problem == nil)
        #expect(await model.send())
        #expect(names(server) == ["Offer.pdf"])
    }

    @Test func anotherOneThatCameWithItIsShownBeforeItGoes() async throws {
        let server = SampleServer()
        let (_, model) = try await opened(server)
        let gate = server.hold(upload)
        model.add([NewFile(name: "Offer.pdf", data: Data(repeating: 7, count: 12))])
        let sending = Task { await model.send() }
        try await waitUntil("it goes up") { server.asked(upload) == 1 }
        // As heavy as the person's own, which says nothing of which is whose.
        let other = DraftFile(id: "dfl_9", filename: "all.zip", mimeType: "application/zip", size: 12)
        _ = server.changeDraft("drf_1", by: claude) { $0.files = [other] }
        await gate.open()
        #expect(await !sending.value)
        #expect(model.files.map(\.name) == ["all.zip", "Offer.pdf"] && model.problem == ComposeModel.filesChanged)
        #expect(server.draft("drf_1")?.state == .draft)
    }

    @Test func oneThatCameWhileAnotherWasTakenOffIsShownBeforeItGoes() async throws {
        let server = SampleServer()
        _ = server.changeDraft("drf_1", by: phone) { $0.files = [zip] }
        let (_, model) = try await opened(server)
        // Taking off a file of one's own is no news either.
        let more = DraftFile(id: "dfl_10", filename: "more.zip", mimeType: "application/zip", size: 11)
        _ = server.changeDraft("drf_1", by: claude) { $0.files?.append(more) }
        let file = try #require(model.files.first)
        await model.remove(file)
        #expect(model.files.map(\.name) == ["more.zip"] && model.problem == ComposeModel.filesChanged)
        let last = try #require(model.files.first)
        model.problem = nil
        await model.remove(last)
        #expect(model.files.isEmpty && model.problem == nil)
    }
}
