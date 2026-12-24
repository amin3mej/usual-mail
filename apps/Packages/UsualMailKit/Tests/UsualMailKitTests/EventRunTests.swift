import Foundation
import Testing

@testable import UsualMailKit

/// What one action on thousands of mails brings over the event stream: taken together, written once, read once.
struct GatheredUpdatesTests {
    private func event(_ number: Int) -> EventStream.Update {
        .event(.triagePending(inboxId: "inb_\(number)", count: number))
    }

    @Test func whatCameMeanwhileIsTakenTogetherInOrder() async throws {
        let (updates, source) = AsyncStream.makeStream(of: EventStream.Update.self)
        var gathered = GatheredUpdates(updates).makeAsyncIterator()
        source.yield(event(1))
        #expect(await gathered.next() == [event(1)])
        for number in 2...500 { source.yield(event(number)) }
        var taken: [EventStream.Update] = []
        var takes = 0
        while taken.count < 499, let more = await gathered.next() {
            taken += more
            takes += 1
        }
        #expect(taken == (2...500).map(event))
        #expect(takes < 499)

        // What is left when the stream ends still comes, then nothing.
        source.yield(event(501))
        source.finish()
        #expect(await gathered.next() == [event(501)])
        #expect(await gathered.next() == nil)
    }

    @Test func noLongerListenedToItLetsGoOfTheStream() async throws {
        let (updates, source) = AsyncStream.makeStream(of: EventStream.Update.self)
        let ended = Gate()
        source.onTermination = { _ in Task { await ended.open() } }
        let listening = Task { for await _ in GatheredUpdates(updates) {} }
        source.yield(event(1))
        listening.cancel()
        await ended.wait()
    }
}

/// A run of events in the store (`EventRun`).
@MainActor
struct EventRunTests {
    private func archived(_ server: SampleServer, _ numbers: ClosedRange<Int>) -> [MailThread] {
        SampleData.manyIDs(numbers).map { id in server.change(id) { $0.done = true } }
    }

    @Test func aRunIsOneChangeOfTheLists() async throws {
        let server = SampleServer(.many(300), bulk: true)
        let store = try await filledStore(server)
        var counts = store.counts ?? server.data.counts
        counts.version += 1
        counts.all.unread += 1
        let events = archived(server, 1...300).map(MailEvent.threadChanged)
        let before = store.listsRevision
        await store.receive(events + [.countsChanged(counts), .triagePending(inboxId: "inb_harbor", count: 4)])
        #expect(store.listsRevision == before + 1)
        #expect(store.offers.isEmpty && store.counts == counts && store.triagePending["inb_harbor"] == 4)
        #expect(try await store.local.thread(id: "many_300")?.done == true)
    }

    @Test func otherEventsKeepTheirPlaceInTheOrder() async throws {
        let server = SampleServer(.many(3), bulk: true)
        let store = try await filledStore(server)
        let changed = archived(server, 1...3)
        await store.receive([
            .threadChanged(changed[0]), .threadChanged(changed[1]),
            .threadRemoved(threadId: "many_1", inboxId: "inb_northwind"),
            .threadChanged(changed[2]),
        ])
        // Removed after it changed, so it is gone for good.
        #expect(try await store.local.thread(id: "many_1") == nil)
        #expect(try await store.local.thread(id: "many_2")?.done == true)
        #expect(try await store.local.thread(id: "many_3")?.done == true)
        #expect(store.offers.isEmpty)
        // And one that comes back after it was removed is there.
        await store.receive([
            .threadRemoved(threadId: "many_2", inboxId: "inb_northwind"),
            .threadChanged(server.change("many_2") { $0.done = false }),
        ])
        #expect(store.offers == ["many_2"])
    }

    @Test func theNewestCopyOfAThreadStands() async throws {
        let server = SampleServer(.many(1), bulk: true)
        let store = try await filledStore(server)
        let first = server.change("many_1") { $0.done = true }
        let second = server.change("many_1") { $0.done = false }
        await store.receive([.threadChanged(second), .threadChanged(first)])
        #expect(store.offers == ["many_1"])
        #expect(try await store.local.thread(id: "many_1")?.version == second.version)
    }

    @Test func theOpenMailIsFetchedOnceForAllOfThem() async throws {
        let server = SampleServer(.many(2), bulk: true)
        let store = try await filledStore(server)
        await store.open(threadID: "many_1")
        let asked = server.asked("GET /v1/threads/many_1")
        let events = (1...5).map { _ in MailEvent.threadChanged(server.change("many_1") { $0.done.toggle() }) }
        await store.receive(events)
        try await waitUntil("its detail is asked for") { server.asked("GET /v1/threads/many_1") > asked }
        try await Task.sleep(for: .milliseconds(50))
        #expect(server.asked("GET /v1/threads/many_1") == asked + 1)
    }

    @Test func aPersonsRecordsOfMailThisDeviceLacksFetchNothing() async throws {
        let server = SampleServer(.many(40), bulk: true)
        let store = try await makeStore(server, local: try LocalStore())
        await store.loadFromDisk()
        _ = try await server.client().act(.done, onAllFrom: SampleData.bulkSender)
        let batch = try #require(server.data.actions.last?.batch)
        let records = server.events(of: batch).filter { if case .actionRecorded = $0 { true } else { false } }
        #expect(records.count == 40)
        let asked = server.requests.count
        await store.receive(records)
        try await Task.sleep(for: .milliseconds(50))
        #expect(server.requests.count == asked)

        // One that went wrong needs a look, and an agent's shows in Handled: with their mail.
        guard case .actionRecorded(var failed) = records[0], case .actionRecorded(var agents) = records[1] else {
            return
        }
        failed.state = .failed
        failed.error = "The mailbox refused it."
        failed.version += 1
        agents.actor = .agent(agentId: "dev_agent_1", name: "Claude Code")
        agents.version += 1
        await store.receive([.actionRecorded(failed), .actionRecorded(agents)])
        try await waitUntil("both mails are here") { server.requests.count == asked + 2 }
        let paths = Set(server.requests.suffix(2).map(\.pathAndQuery))
        #expect(paths == ["/v1/threads/\(failed.threadId)", "/v1/threads/\(agents.threadId)"])
    }

    @Test func whatTheStreamPilesUpIsAppliedTogether() async throws {
        let server = SampleServer(.many(200), bulk: true)
        let feed = StreamFeed()
        server.script(feed)
        let now = server.data.now
        let store = MailStore(
            client: server.client(), local: try LocalStore(), events: EventStream(client: server.client()),
            clock: { now })
        let following = Task { await store.start() }
        defer { following.cancel() }
        try await waitUntil("the copy is level") { store.offers.count == 200 && !store.mayBeBehind }
        let before = store.listsRevision
        feed.send(archived(server, 1...200).map(MailEvent.threadChanged))
        try await waitUntil("all of them are done") { store.offers.isEmpty }
        #expect(store.listsRevision - before < 100)
    }
}

/// The mailbox's refusal of something the person did, which comes after the server took it: the server puts the mail
/// back, and the strip has to say so.
@MainActor
struct MailboxRefusalTests {
    private func refused(_ record: ActionRecord) -> ActionRecord {
        var record = record
        record.state = .failed
        record.undoable = false
        record.error = "The mailbox is read-only."
        record.version += 1
        return record
    }

    @Test func thoseOfOneActionAddUp() async throws {
        let server = SampleServer(.many(4), bulk: true)
        let store = try await filledStore(server)
        await store.perform(.done, on: SampleData.manyIDs(1...4))
        let records = try #require(store.lastAction?.records)
        await store.receive([.actionRecorded(refused(records[0])), .actionRecorded(refused(records[1]))])
        let first = try #require(store.refusedAsk)
        #expect(first.count == 2 && first.action == .done && first.sender == nil)
        #expect(first.reason == .mailbox("The mailbox is read-only."))
        // The rest of it can still be taken back.
        #expect(store.lastAction?.records.map(\.id) == records[2...].map(\.id))
        await store.receive(.actionRecorded(refused(records[2])))
        #expect(store.refusedAsk?.count == 3 && store.refusedAsk?.id == first.id)

        // One it has said may still change, as when it gets a note.
        var again = refused(records[2])
        again.note = "Tried twice."
        again.version += 1
        await store.receive(.actionRecorded(again))
        #expect(store.refusedAsk?.count == 3 && store.lastAction?.records.map(\.id) == [records[3].id])
        await store.receive(.actionRecorded(refused(records[3])))
        #expect(store.refusedAsk?.count == 4 && store.lastAction == nil)
    }

    @Test func eachActionHasItsOwn() async throws {
        let server = SampleServer(.many(2), bulk: true)
        let store = try await filledStore(server)
        await store.perform(.trash, on: ["many_1"])
        let trashed = try #require(store.lastAction?.records.first)
        await store.perform(.done, on: ["many_2"])
        let done = try #require(store.lastAction?.records.first)
        await store.receive(.actionRecorded(refused(trashed)))
        #expect(store.lastAction?.records.map(\.id) == [done.id], "the one before it isn't the strip's any more")
        await store.receive(.actionRecorded(refused(done)))
        let newest = try #require(store.refusedAsk)
        #expect(newest.action == .done && store.lastAction == nil)
        await store.perform(.done, on: ["many_1"])
        let last = try #require(store.lastAction?.records.first)
        await store.receive(.actionRecorded(refused(last)))
        #expect(store.refusedAsk?.action == .done && store.refusedAsk?.count == 1)
        #expect(store.refusedAsk?.id != newest.id)
    }

    @Test func nobodyElsesCount() async throws {
        let server = SampleServer(.many(1), bulk: true)
        let store = try await filledStore(server)
        await store.markRead(opening: ["many_1"])  // the app's own
        let own = try #require(server.data.actions.last)
        await store.receive(.actionRecorded(refused(own)))
        let agents = try #require(server.data.actions.first { $0.actor.kind == "agent" && $0.state == .applied })
        await store.receive(.actionRecorded(refused(agents)))
        #expect(store.refusedAsk == nil)
    }

    @Test func thoseOfAWholeSendersMailNameThem() async throws {
        let server = SampleServer(.many(30), bulk: true)
        let store = try await filledStore(server)
        await store.act(.done, onAllFrom: server.senderMail(SampleData.bulkSender))
        let batch = try #require(store.lastAction?.sender?.batch)
        let records = server.data.actions.filter { $0.batch == batch }
        await store.receive(server.events(of: batch))
        #expect(store.refusedAsk == nil)
        await store.receive(records.prefix(12).map { .actionRecorded(refused($0)) })
        #expect(store.refusedAsk?.count == 12 && store.refusedAsk?.sender == "Bulk Offers")
        #expect(store.lastAction?.count == 18 && store.lastAction?.sender?.batch == batch)
        await store.receive(records.dropFirst(12).map { .actionRecorded(refused($0)) })
        #expect(store.refusedAsk?.count == 30 && store.lastAction == nil)
    }
}
