import Foundation
import Testing

@testable import UsualMailKit

/// A draft somebody else changes while a composer has it open (`ComposeModel+Following`): the composer shows the newer
/// words, and what goes out is what stood on the screen.
@MainActor
struct ComposeFollowingTests {
    /// As the sample has the draft's writer.
    let claude = Doer.agent(agentId: "dev_agent_1", name: "Claude Code")
    let changedByClaude = "Claude Code just changed this draft. Read it again before you send it."
    let phone = Doer.person(deviceId: "dev_phone")
    let other = Address(email: "other@elsewhere.example")

    /// The sample's draft open in a composer, at a time a test moves.
    private func opened(
        _ server: SampleServer = SampleServer(), _ clock: HandClock = HandClock()
    ) async throws -> (SampleServer, MailStore, ComposeModel) {
        let store = MailStore(client: server.client(), local: try await LocalStore.sample(), clock: { clock.now })
        await store.refresh()
        await store.loadServerInfo()
        return (server, store, await composer(.draft("drf_1"), store))
    }

    @Test func whatAnAgentWritesOverItsOpenDraftShowsAndSaysSo() async throws {
        let time = HandClock()
        let (server, store, model) = try await opened(SampleServer(), time)
        let changed = server.changeDraft("drf_1", by: claude) {
            $0.body = "Here is everything you asked for."
            $0.bcc = [other]
            $0.files = [DraftFile(id: "dfl_9", filename: "all.zip", mimeType: "application/zip", size: 10)]
        }
        await store.receive(.draftChanged(changed))
        #expect(model.body == "Here is everything you asked for.")
        #expect(model.bcc == [other])
        #expect(model.files.map(\.name) == ["all.zip"])
        #expect(model.problem == changedByClaude)
        #expect(!model.needsSaving)
        // Pressed as the words changed: that was about the ones before.
        #expect(await !model.send())
        #expect(model.phase == .writing)
        #expect(model.problem == changedByClaude)
        #expect(server.draft("drf_1")?.state == .draft)
        time.advance(by: ComposeModel.justReplaced)
        #expect(await model.send())
        #expect(server.draft("drf_1")?.state == .queued)
        #expect(server.draft("drf_1")?.body == "Here is everything you asked for.")
    }

    @Test func whatChangedUnseenIsShownInsteadOfSent() async throws {
        let time = HandClock()
        let (server, _, model) = try await opened(SampleServer(), time)
        // The event never came: the phone was locked, or the stream was down.
        _ = server.changeDraft("drf_1", by: claude) { $0.body = "Something else entirely." }
        #expect(await !model.send())
        #expect(model.phase == .writing)
        #expect(model.body == "Something else entirely.")
        #expect(model.problem == changedByClaude)
        #expect(server.draft("drf_1")?.state == .draft)
        // The second click of a double one.
        #expect(await !model.send())
        time.advance(by: 5)
        #expect(await model.send())
        #expect(server.draft("drf_1")?.body == "Something else entirely.")
        #expect(server.draft("drf_1")?.state == .queued)
    }

    /// One thing of a draft, changed alone.
    struct Change: Sendable, CustomTestStringConvertible {
        let testDescription: String
        let make: @Sendable (inout Draft) -> Void

        static let someone = Address(email: "someone@elsewhere.example")
        static let all = [
            Change(testDescription: "the inbox") { $0.inboxId = "inb_harbor" },
            Change(testDescription: "the address it goes from") { $0.from = "studio@elsewhere.example" },
            Change(testDescription: "to") { $0.to.append(someone) },
            Change(testDescription: "cc") { $0.cc.append(someone) },
            Change(testDescription: "bcc") { $0.bcc.append(someone) },
            Change(testDescription: "the subject") { $0.subject += "!" },
            Change(testDescription: "the words") { $0.body += "!" },
            Change(testDescription: "the mail quoted under it") { $0.quote = !($0.quote ?? false) },
            Change(testDescription: "a file") {
                $0.files = [DraftFile(id: "dfl_9", filename: "all.zip", mimeType: "application/zip", size: 10)]
            },
        ]
    }

    @Test(arguments: Change.all) func eachThingAloneCountsAsAChange(_ change: Change) async throws {
        let (server, _, model) = try await opened()
        let changed = server.changeDraft("drf_1", by: phone, change.make)
        #expect(await !model.send())
        #expect(model.problem == "This draft was just changed on another device. Read it again before you send it.")
        // All of it shows.
        var shown = DraftInput(editing: changed)
        shown.quote = changed.quote ?? false
        #expect(model.input() == shown)
        #expect(model.files.map(\.id) == (changed.files ?? []).map(\.id))
        #expect(server.draft("drf_1")?.state == .draft)
    }

    @Test func anotherDraftChangesNothingHere() async throws {
        let (server, store, model) = try await opened()
        let words = model.body
        let second = await composer(.reply(threadId: "thr_7"), store)
        second.body = "The second one."
        #expect(await second.save())
        let changed = server.changeDraft(try #require(second.draftId), by: claude) {
            $0.body = "Changed."
            $0.version = 40
        }
        await store.receive(.draftChanged(changed))
        #expect(second.body == "Changed." && second.problem == changedByClaude)
        #expect(model.body == words && model.problem == nil)
    }

    @Test func oneThatStillSaysTheSameGoesOutAtOnce() async throws {
        let (server, store, model) = try await opened()
        // Planned on another device and taken back there, say.
        _ = server.changeDraft("drf_1", by: phone) { _ in }
        #expect(await model.send())
        #expect(server.draft("drf_1")?.state == .queued)
        #expect(store.shownOutgoing != nil)
    }

    @Test func theirOtherDeviceWritesOnHereWithoutAWord() async throws {
        let (server, store, model) = try await opened()
        await store.receive(.draftChanged(server.changeDraft("drf_1", by: phone) { $0.body = "Longer now." }))
        #expect(model.body == "Longer now.")
        #expect(model.problem == nil)
        #expect(!model.needsSaving)
        // What is typed here goes on from there.
        model.body += " And longer."
        #expect(await model.save())
        #expect(server.draft("drf_1")?.body == "Longer now. And longer.")
    }

    @Test func whatIsTypedHereStaysAndGoesOverWhatAnAgentWrote() async throws {
        let (server, store, model) = try await opened()
        model.body = "My own words."
        await store.receive(.draftChanged(server.changeDraft("drf_1", by: claude) { $0.body = "The agent's." }))
        #expect(model.body == "My own words.")
        #expect(model.problem == nil)
        #expect(await model.send())
        #expect(server.draft("drf_1")?.body == "My own words." && model.note == nil)
        #expect(server.draft("drf_1")?.createdBy == .person(deviceId: "dev_test"))
    }

    @Test func aChangeThatCameDuringASaveShowsAfterIt() async throws {
        let (server, store, model) = try await opened()
        model.body = "Mine."
        let saving = Task { await model.save() }
        while server.draft("drf_1")?.body != "Mine." { await Task.yield() }
        // The other device changed it right after, and its event is here before the save's answer.
        let theirs = server.changeDraft("drf_1", by: phone) { $0.body = "Mine. And theirs." }
        model.follow(theirs)
        #expect(await saving.value)
        #expect(model.body == "Mine. And theirs.")
        _ = store
    }

    @Test func aFileOnItsWayUpShowsOnceAndWhatChangedMeanwhileAfterIt() async throws {
        let (server, store, model) = try await opened()
        let answer = server.holdAnswer("POST /v1/drafts/drf_1/files")
        model.add([NewFile(name: "One.pdf", data: Data("one".utf8))])
        try await waitUntil("the server has the file") { server.draft("drf_1")?.files?.count == 1 }
        // The event of its own upload, before the answer to it.
        await store.receive(.draftChanged(try #require(server.draft("drf_1"))))
        #expect(model.files.map(\.name) == ["One.pdf"] && model.isAddingFiles)
        await store.receive(.draftChanged(server.changeDraft("drf_1", by: phone) { $0.subject = "With the plan" }))
        #expect(model.files.count == 1 && model.subject != "With the plan")
        await answer.open()
        try await waitUntil("the upload is over") { !model.isAddingFiles && model.subject == "With the plan" }
        #expect(model.files.map(\.state) == [.added] && model.problem == nil)
    }

    @Test func aRefreshBringsWhatWasMissed() async throws {
        let (server, store, model) = try await opened()
        _ = server.changeDraft("drf_1", by: claude) { $0.body = "While the stream was down." }
        await store.refresh()
        #expect(model.body == "While the stream was down.")
        #expect(model.problem == changedByClaude)
    }

    @Test func anOlderCopyChangesNothing() async throws {
        let (server, store, model) = try await opened()
        let older = server.draft("drf_1")!
        model.body = "Mine."
        #expect(await model.save())
        await store.receive(.draftChanged(older))
        #expect(model.body == "Mine.")
    }

    // MARK: Planned

    @Test func onePlannedShowsItsNewTimeAndIsWrittenOnOnceTakenBackElsewhere() async throws {
        let server = SampleServer()
        let soon = server.data.now.addingTimeInterval(3_600)
        let later = server.data.now.addingTimeInterval(86_400)
        _ = server.changeDraft("drf_1", by: phone) {
            $0.state = .queued
            $0.sendAt = soon
        }
        let (_, store, model) = try await opened(server)
        #expect(model.phase == .planned(soon))
        let moved = server.changeDraft("drf_1", by: phone) {
            $0.sendAt = later
            $0.body = "Better words."
        }
        await store.receive(.draftChanged(moved))
        #expect(model.phase == .planned(later))
        #expect(model.body == "Better words.")
        let back = server.changeDraft("drf_1", by: phone) {
            $0.state = .draft
            $0.sendAt = nil
        }
        await store.receive(.draftChanged(back))
        #expect(model.phase == .writing)
    }

    // MARK: What the server refuses

    @Test func onePlannedOnAnotherDeviceIsShownSoInsteadOfSent() async throws {
        let (server, store, model) = try await opened()
        let soon = server.data.now.addingTimeInterval(3_600)
        _ = server.changeDraft("drf_1", by: phone) {
            $0.state = .queued
            $0.sendAt = soon
        }
        #expect(await !model.send())
        #expect(model.phase == .planned(soon) && store.shownOutgoing == nil)
        // It goes out while it shows here.
        await store.receive(.draftChanged(server.letGo("drf_1")))
        #expect(model.phase == .gone(ComposeModel.alreadySent))
    }

    @Test func oneSentFromAnotherDeviceSaysSo() async throws {
        let (server, store, model) = try await opened()
        _ = server.letGo("drf_1")
        #expect(await !model.send())
        #expect(model.phase == .gone(ComposeModel.alreadySent) && store.shownOutgoing == nil)
        #expect(!store.lists.drafts.contains { $0.id == "drf_1" } || store.isRefreshing)
    }

    @Test func aRefreshThatFindsItSentSaysSo() async throws {
        let (server, store, model) = try await opened()
        _ = server.letGo("drf_1")
        await store.refresh()
        #expect(model.phase == .gone(ComposeModel.alreadySent))
        // Deleted, it stays: what is written may still be wanted.
        let second = await composer(.reply(threadId: "thr_7"), store)
        second.body = "Thank you"
        await second.save()
        server.state.withLock { $0.data.drafts.removeAll { $0.id == second.draftId } }
        await store.refresh()
        #expect(second.phase == .writing && second.body == "Thank you")
    }

    @Test func aPauseThisDeviceHasNotHeardOfKeepsItOpen() async throws {
        let (server, _, model) = try await opened()
        server.state.withLock { state in
            for index in state.data.inboxes.indices { state.data.inboxes[index].status = .paused }
        }
        #expect(await !model.send())
        #expect(model.phase == .writing)
        #expect(model.problem == "This inbox is paused, so it can't send mail. Resume it first.")
        #expect(server.draft("drf_1")?.state == .draft)
    }

    @Test func oneDeletedElsewhereIsSentOnlyWhenAskedAgain() async throws {
        let time = HandClock()
        let (server, _, model) = try await opened(SampleServer(), time)
        let words = model.body
        server.state.withLock { $0.data.drafts.removeAll { $0.id == "drf_1" } }
        #expect(await !model.send())
        #expect(model.problem == ComposeModel.notThisOne)
        #expect(model.note == ComposeModel.parted(.deleted, withoutFiles: false))
        #expect(model.body == words)
        // The second click of a double one.
        #expect(await !model.send())
        time.advance(by: 5)
        #expect(await model.send())
        #expect(server.data.drafts.contains { $0.body == words && $0.state == .queued && $0.id != "drf_1" })
    }

    @Test func itsFilesGoneWithItAreSaidAndNotLeftOutInSilence() async throws {
        let time = HandClock()
        let (server, store, model) = try await opened(SampleServer(), time)
        await store.receive(
            .draftChanged(
                server.changeDraft("drf_1", by: phone) {
                    $0.files = [DraftFile(id: "dfl_9", filename: "offer.pdf", mimeType: "application/pdf", size: 10)]
                }))
        #expect(model.files.map(\.name) == ["offer.pdf"])
        time.advance(by: 5)
        server.state.withLock { $0.data.drafts.removeAll { $0.id == "drf_1" } }
        // Changed here meanwhile, so Send saves it first: as a new draft, without the file.
        model.body += " And more."
        #expect(await !model.send())
        #expect(model.problem == ComposeModel.notThisOne)
        #expect(model.note == ComposeModel.parted(.deleted, withoutFiles: true))
        #expect(model.files.isEmpty)
        #expect(!server.data.drafts.contains { $0.state == .queued && $0.body == model.body })
    }
}
