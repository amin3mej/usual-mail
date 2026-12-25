import Foundation
import Testing

@testable import UsualMailKit

/// Sending from the composer and what happens to the mail then (`MailStore.outgoing`): held to be taken back, planned,
/// sent or not, by events and without them.
@MainActor
struct OutgoingTests {
    private func written(_ server: SampleServer) async throws -> (ComposeModel, MailStore) {
        let store = try await composingStore(server)
        let model = await composer(.reply(threadId: "thr_7"), store)
        model.body = "Thank you!"
        return (model, store)
    }

    @Test func aSentMailIsHeldSoItCanBeTakenBack() async throws {
        let server = SampleServer()
        let (model, store) = try await written(server)
        #expect(await model.send())
        #expect(model.phase == .finished)
        let body = try #require(server.requests.last?.jsonBody)
        #expect(body["undoSeconds"] == 10 && body["tz"] == .string(TimeZone.current.identifier) && body["at"] == nil)
        let mail = try #require(store.shownOutgoing)
        #expect(mail.people == "Lotte Brandt" && mail.canBeTakenBack)
        #expect(mail.state == .held(until: store.now.addingTimeInterval(10)))
        // Taken back, it is a draft again, to write on.
        let draft = try #require(await store.takeBack(draftID: mail.id))
        #expect(draft.state == .draft && store.outgoing.isEmpty && server.draft(mail.id)?.state == .draft)
        let again = await composer(store.composeTarget(for: draft), store)
        #expect(again.phase == .writing && again.body == "Thank you!")
    }

    @Test func eventsSayHowItWent() async throws {
        let server = SampleServer()
        let (model, store) = try await written(server)
        await model.send()
        let id = try #require(store.shownOutgoing?.id)
        var going = try #require(server.draft(id))
        going.state = .sending
        going.sendAt = nil
        going.version += 1
        await store.receive(.draftChanged(going))
        #expect(store.shownOutgoing?.state == .going && store.shownOutgoing?.canBeTakenBack == false)
        await store.receive(.draftChanged(server.letGo(id)))
        #expect(store.shownOutgoing?.state == .sent(note: nil))
        await store.receive(.draftRemoved(draftId: id, inboxId: "inb_harbor"))
        #expect(store.shownOutgoing?.state == .sent(note: nil))  // that is its end, not a deletion
        store.forgetOutgoing(id)
        #expect(store.shownOutgoing == nil && !store.lists.drafts.contains { $0.id == id })
    }

    @Test func aRefusedMailSaysWhyAndStays() async throws {
        let server = SampleServer()
        server.state.withLock { $0.sendRefusal = "The mail server refused lotte@brandtphoto.example." }
        let (model, store) = try await written(server)
        await model.send()
        let id = try #require(store.shownOutgoing?.id)
        await store.receive(.draftChanged(server.letGo(id)))
        #expect(store.shownOutgoing?.state == .failed("The mail server refused lotte@brandtphoto.example."))
        #expect(store.lists.drafts.first { $0.id == id }?.state == .failed)
        // Sent again from the composer, it is held again.
        server.state.withLock { $0.sendRefusal = nil }
        let again = await composer(.draft(id), store)
        #expect(again.failure == "The mail server refused lotte@brandtphoto.example.")
        #expect(await again.send())
        #expect(store.outgoing.count == 1 && store.shownOutgoing?.canBeTakenBack == true)
    }

    @Test func undoPressedTooLateSaysSo() async throws {
        let server = SampleServer()
        let (model, store) = try await written(server)
        await model.send()
        let id = try #require(store.shownOutgoing?.id)
        _ = server.letGo(id)
        #expect(await store.takeBack(draftID: id) == nil)
        #expect(store.problem?.message == MailStore.tooLateToTakeBack)
    }

    /// The phone is locked right after Send: the events are missed, and the refresh on coming back says how it went.
    @Test func aRefreshSaysHowItWentWhenTheEventsWereMissed() async throws {
        let server = SampleServer()
        let time = HandClock()
        let store = MailStore(client: server.client(), local: try await LocalStore.sample(), clock: { time.now })
        await store.loadFromDisk()
        let model = await composer(.reply(threadId: "thr_7"), store)
        model.body = "Thank you!"
        await model.send()
        let id = try #require(store.shownOutgoing?.id)
        await store.refresh()
        #expect(store.shownOutgoing?.canBeTakenBack == true)  // still held
        _ = server.letGo(id)
        time.advance(by: 60)
        await store.refresh()
        #expect(store.shownOutgoing?.state == .sent(note: nil))
        // One that failed is listed with why.
        store.forgetOutgoing(id)
        server.state.withLock { $0.sendRefusal = "The mailbox is full." }
        let second = await composer(.reply(threadId: "thr_7"), store)
        second.body = "One more thing"
        await second.send()
        let other = try #require(store.shownOutgoing?.id)
        _ = server.letGo(other)
        time.advance(by: 60)
        await store.refresh()
        #expect(store.shownOutgoing?.state == .failed("The mailbox is full."))
    }

    @Test func undoOfTheOneJustSentComesBeforeOneThatFailed() async throws {
        let server = SampleServer()
        let time = HandClock()
        let store = MailStore(client: server.client(), local: try await LocalStore.sample(), clock: { time.now })
        await store.refresh()
        server.state.withLock { $0.sendRefusal = "The mailbox is full." }
        let first = await composer(.reply(threadId: "thr_7"), store)
        first.body = "One"
        await first.send()
        let failed = try #require(store.shownOutgoing?.id)
        await store.receive(.draftChanged(server.letGo(failed)))
        server.state.withLock { $0.sendRefusal = nil }
        time.advance(by: 60)
        let second = await composer(.reply(threadId: "thr_1"), store)
        second.body = "Two"
        #expect(await second.send())
        #expect(store.shownOutgoing?.id == second.draftId && store.shownOutgoing?.canBeTakenBack == true)
        // Its ten seconds over, the one that didn't go is what matters.
        time.advance(by: 10)
        #expect(store.shownOutgoing?.id == failed)
    }

    @Test func aMailPlannedForLaterWaitsAndCanBeChanged() async throws {
        let server = SampleServer()
        let (model, store) = try await written(server)
        let tomorrow = time("2026-11-17T07:00:00Z")
        #expect(await model.send(at: tomorrow))
        #expect(server.requests.last?.jsonBody?["at"] == "2026-11-17T07:00:00Z")
        #expect(server.requests.last?.jsonBody?["undoSeconds"] == nil)
        let id = try #require(store.shownOutgoing?.id)
        #expect(store.shownOutgoing?.state == .planned(tomorrow))
        #expect(store.lists.drafts.first { $0.id == id }?.state == .queued)
        // Looking at it changes nothing, and closing it leaves its time.
        let looked = await composer(.draft(id), store)
        #expect(looked.phase == .planned(tomorrow) && looked.body == "Thank you!" && !looked.canSend)
        #expect(await looked.close())
        #expect(server.draft(id)?.state == .queued)
        // Taken back to change it, it remembers when it was to go.
        let changed = await composer(.draft(id), store)
        await changed.takeBack()
        #expect(changed.phase == .writing && changed.wasPlanned == tomorrow && server.draft(id)?.state == .draft)
        changed.body = "Thank you, Lotte!"
        #expect(await changed.send(at: tomorrow))
        #expect(server.draft(id)?.state == .queued && server.draft(id)?.body == "Thank you, Lotte!")
        // Or thrown away: it doesn't go out.
        let dropped = await composer(.draft(id), store)
        #expect(await dropped.discard())
        #expect(server.draft(id) == nil && store.outgoing.isEmpty)
    }

    @Test func aPlannedMailThatFailedIsSaidWhicheverDevicePlannedIt() async throws {
        let store = try await composingStore(SampleServer())
        var failed = try #require(SampleData.bundled.drafts.first { $0.id == "drf_3" })
        failed.state = .failed
        failed.sendAt = nil
        failed.error = "The mail server refused ines@lumen.example."
        failed.version += 2
        await store.receive(.draftChanged(failed))
        #expect(store.shownOutgoing?.state == .failed("The mail server refused ines@lumen.example."))
        #expect(store.shownOutgoing?.people == "Ines Carvalho")
        // A change to a draft that failed before is no news.
        store.forgetOutgoing("drf_3")
        failed.version += 1
        await store.receive(.draftChanged(failed))
        #expect(store.outgoing.isEmpty)
    }

    @Test func nobodyToSendToKeepsItOpen() async throws {
        let server = SampleServer()
        let store = try await composingStore(server)
        let model = await composer(.new(inboxId: "inb_harbor"), store)
        model.body = "Hello"
        #expect(!model.canSend)
        #expect(await !model.send())
        #expect(model.problem == "Say who it goes to first." && model.phase == .writing)
    }

    @Test func aPausedInboxSaysSoInTheComposer() async throws {
        let server = SampleServer()
        let store = try await composingStore(server)
        #expect(await store.updateInbox("inb_harbor", InboxPatch(paused: true)))
        let model = await composer(.reply(threadId: "thr_7"), store)
        model.body = "Thank you!"
        #expect(await !model.send())
        #expect(model.phase == .writing)
        #expect(
            model.problem
                == "Harbor & Pine is paused, so nothing is sent from it. The draft is kept: send it once the inbox is resumed."
        )
        #expect(store.problem == nil && store.outgoing.isEmpty)
    }
}
