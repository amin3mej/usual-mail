import Foundation
import Testing

@testable import UsualMailKit

/// Readings of the copy that are out of date by the time they end: one that ends after a later one shows nothing
/// (`Readings`), and an action made on what one read goes on top of what has come since (`PendingChanges.overtaken`).
@MainActor
struct ListReadingsTests {
    /// Does `work` until it has read `part` from the copy, and holds it there until the gate opens; what reads after it
    /// goes on.
    private func holding<Result: Sendable>(
        _ part: CopyPart, of store: MailStore, in work: @escaping @MainActor () async -> Result
    ) async throws -> (early: Task<Result, Never>, Gate) {
        let gate = Gate()
        var held = false
        store.haveRead = {
            guard $0 == part, !held else { return }
            held = true
            await gate.wait()
        }
        let early = Task { await work() }
        try await waitUntil("it has read") { held }
        return (early, gate)
    }

    @Test func theLastToBeginWins() {
        var readings = Readings()
        let (first, second, third) = (readings.begin(), readings.begin(), readings.begin())
        #expect(readings.shows(first) && readings.isShown(first))
        #expect(readings.shows(third) && readings.isShown(third) && !readings.isShown(first))
        #expect(!readings.shows(second) && readings.isShown(third))
    }

    @Test func aMailArchivedMeanwhileDoesNotComeBack() async throws {
        let store = try await filledStore(SampleServer())
        try #require(store.lists.home.contains { $0.id == "thr_1" })
        let (early, gate) = try await holding(.lists, of: store) { await store.reloadLists() }
        await store.perform(.done, on: ["thr_1"])
        #expect(!store.lists.home.contains { $0.id == "thr_1" })
        await gate.open()
        #expect(await early.value, "it could read")
        #expect(!store.lists.home.contains { $0.id == "thr_1" })
    }

    @Test func theCountsStayTheLatest() async throws {
        let store = try await filledStore(SampleServer())
        var later = try #require(store.counts)
        later.all.home += 7
        later.version += 1
        let latest = later
        let (early, gate) = try await holding(.status, of: store) { await store.reloadLists() }
        await store.write(RefreshKeep()) { try $0.save(counts: latest) }
        await store.reloadLists()
        #expect(store.counts == latest)
        await gate.open()
        _ = await early.value
        #expect(store.counts == latest)
    }

    @Test func theOpenMailStaysTheLatest() async throws {
        let store = try await filledStore(SampleServer())
        await store.open(threadID: "thr_1")
        try #require(store.openThread?.thread.done == false)
        let (early, gate) = try await holding(.openThread, of: store) { await store.reloadLists() }
        await store.perform(.done, on: ["thr_1"])
        #expect(store.openThread?.thread.done == true)
        await gate.open()
        _ = await early.value
        #expect(store.openThread?.thread.done == true)
    }

    @Test func theCopyAMailOpensWithIsTheLatestToo() async throws {
        let server = SampleServer()
        let store = try await filledStore(server)
        // The server's own copy comes later.
        let answer = server.hold("GET /v1/threads/thr_1")
        let (opening, gate) = try await holding(.openThread, of: store) {
            await store.open(threadID: "thr_1", markingRead: false)
        }
        await store.perform(.done, on: ["thr_1"])
        #expect(store.openThread?.thread.done == true)
        await gate.open()
        try await waitUntil("the server is asked") { server.asked("GET /v1/threads/thr_1") == 1 }
        #expect(store.openThread?.thread.done == true)
        await answer.open()
        await opening.value
        #expect(store.openThread?.thread.done == true)
    }

    @Test func aMailLeftMeanwhileStaysLeft() async throws {
        let store = try await filledStore(SampleServer())
        await store.open(threadID: "thr_1")
        try #require(store.openThread?.thread.id == "thr_1")
        let (early, gate) = try await holding(.openThread, of: store) { await store.reloadLists() }
        await store.open(threadID: nil)
        await gate.open()
        _ = await early.value
        #expect(store.openThread == nil)
    }

    @Test func oneNotOnTheDeviceShowsNothingOfTheMailBefore() async throws {
        let server = SampleServer()
        let store = try await filledStore(server)
        await store.open(threadID: "thr_1")
        await store.write(RefreshKeep()) { try $0.deleteThread(id: "thr_2") }
        let answer = server.hold("GET /v1/threads/thr_2")
        let opening = Task { await store.open(threadID: "thr_2") }
        try await waitUntil("the server is asked") { server.asked("GET /v1/threads/thr_2") == 1 }
        #expect(store.openThread == nil)
        await answer.open()
        await opening.value
        #expect(store.openThread?.thread.id == "thr_2")
        // Taken off the device while it is read, it stays as it shows.
        await store.write(RefreshKeep()) { try $0.deleteThread(id: "thr_2") }
        await store.reloadLists()
        #expect(store.openThread?.thread.id == "thr_2")
    }

    @Test func anActionGoesOnTopOfACopyThatComesAsItIsMade() async throws {
        let server = SampleServer()
        let store = try await filledStore(server)
        let answer = server.hold("POST /v1/actions")
        let (acting, gate) = try await holding(.threads, of: store) { await store.perform(.done, on: ["thr_1"]) }
        await store.receive(.threadChanged(server.change("thr_1") { $0.subject = "Newer" }))
        await gate.open()
        try await waitUntil("the server is asked") { server.asked("POST /v1/actions") == 1 }
        #expect(!store.lists.home.contains { $0.id == "thr_1" }, "it shows before the server answers")
        let shown = try await store.local.thread(id: "thr_1")
        #expect(shown?.done == true && shown?.subject == "Newer")
        await answer.open()
        await acting.value
        #expect(try await store.local.thread(id: "thr_1") == server.thread("thr_1"))
    }

    @Test func refusedItIsTheNewerCopyAgain() async throws {
        let server = SampleServer()
        let store = try await filledStore(server)
        server.failOnce("POST /v1/actions", with: .error("internal", "The server had a problem", status: 500))
        let (acting, gate) = try await holding(.threads, of: store) { await store.perform(.done, on: ["thr_1"]) }
        let newer = server.change("thr_1") { $0.subject = "Newer" }
        await store.receive(.threadChanged(newer))
        await gate.open()
        await acting.value
        #expect(try await store.local.thread(id: "thr_1") == newer && !newer.done)
        #expect(store.lists.home.contains { $0.id == "thr_1" })
    }
}
