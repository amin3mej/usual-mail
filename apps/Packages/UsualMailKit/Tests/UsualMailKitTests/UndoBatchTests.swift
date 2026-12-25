import Foundation
import Testing

@testable import UsualMailKit

/// Taking back what one call did to several mails, with one call (docs/contract.md, "Undo").
@MainActor
struct UndoBatchTests {
    private static let undo = "POST /v1/actions/undo"

    /// Three offers archived together, after one mail on its own.
    private func archived(_ server: SampleServer) async throws -> MailStore {
        let store = try await filledStore(server)
        await store.perform(.done, on: ["thr_1"])
        await store.perform(.done, on: SampleData.manyIDs(1...3))
        return store
    }

    private func done(_ server: SampleServer) -> Set<String> {
        Set(server.data.threads.filter { $0.done && $0.id.hasPrefix("many_") }.map(\.id))
    }

    @Test func oneRequestPutsThemAllBackAtOnce() async throws {
        let server = SampleServer(.many(4), bulk: true)
        let store = try await archived(server)
        let batch = try #require(store.lastAction?.records.first?.batch)
        let gate = server.hold(Self.undo)
        let undoing = Task { await store.undoLastAction() }
        try await waitUntil("they are back in Reads") { store.offers.count == 4 }
        await gate.open()
        await undoing.value
        #expect(server.bodies(Self.undo) == [json(#"{"batch":"\#(batch)"}"#)])
        #expect(done(server).isEmpty && store.offers.count == 4)
        // What went as asked shows in the lists.
        #expect(store.undoneStep == nil && store.lastAction == nil && store.undoSnapshots.count == 1)
        let records = try await store.local.actions(threadId: "many_2")
        #expect(records.map(\.state) == [.undone] && records.first?.undoable == false)

        // Its events, older or newer, change nothing.
        await store.receive(server.events(of: batch))
        #expect(store.offers.count == 4)
        #expect(await store.undoNewest() == .action)
        #expect(store.lists.home.contains { $0.id == "thr_1" })
    }

    @Test func thoseChangedSinceStayAndAreCounted() async throws {
        let server = SampleServer(.many(3), bulk: true)
        let store = try await archived(server)
        server.state.withLock { $0.changedSince = ["many_2"] }
        #expect(await store.undoNewest() == .action)
        let step = try #require(store.undoneStep)
        #expect(step.outcome == .undone && step.count == 2 && step.left == 1 && step.sender == nil)
        #expect(Set(step.threadIDs) == ["many_1", "many_3"])
        #expect(store.offers == ["many_1", "many_3"] && done(server) == ["many_2"])
        #expect(try await store.local.actions(threadId: "many_2").map(\.state) == [.applied])

        // All of them changed: too late, and no step any more.
        await store.perform(.done, on: ["many_1", "many_3"])
        server.state.withLock { $0.changedSince = ["many_1", "many_3"] }
        #expect(await store.undoNewest() == .action)
        #expect(store.undoneStep?.outcome == .tooLate && store.undoneStep?.count == 2 && store.undoneStep?.left == 0)
        #expect(store.offers.isEmpty)
        #expect(await store.undoNewest() == .action)
        #expect(store.undoneStep?.threadIDs == ["thr_1"])
    }

    @Test func oneThatCouldNotBeAskedForIsTriedAgain() async throws {
        let server = SampleServer(.many(3), bulk: true)
        let store = try await archived(server)
        server.failOnce(Self.undo, with: .noConnection)
        #expect(await store.undoNewest() == .action)
        #expect(store.undoneStep?.outcome == .failed && store.undoneStep?.count == 3)
        #expect(store.offers.isEmpty)
        #expect(try await store.local.actions(threadId: "many_2").map(\.state) == [.applied])
        #expect(await store.undoNewest() == .action)
        #expect(store.undoneStep?.outcome == .undone && store.offers.count == 3)
        #expect(await store.undoNewest() == .action)
        #expect(await store.undoNewest() == .nothing)
    }

    /// After its inbox was disconnected the server has no such call any more: asked again and again, it would stand in
    /// the way of everything before it.
    @Test func oneTheServerKnowsNothingOfAnyMoreIsNoStep() async throws {
        let server = SampleServer(.many(3), bulk: true)
        let store = try await archived(server)
        server.failOnce(Self.undo, with: .error("not_found", "No such batch", status: 404))
        #expect(await store.undoNewest() == .action)
        #expect(store.undoneStep?.outcome == .tooLate && store.undoneStep?.count == 3 && store.problem == nil)
        #expect(store.offers.isEmpty)
        #expect(await store.undoNewest() == .action)
        #expect(store.undoneStep?.threadIDs == ["thr_1"] && store.undoneStep?.outcome == .undone)
        #expect(await store.undoNewest() == .nothing)
    }

    @Test func norIsOneMailTheServerKnowsNothingOf() async throws {
        let server = SampleServer()
        let store = try await filledStore(server)
        await store.perform(.done, on: ["thr_1"])
        await store.perform(.done, on: ["thr_2"])
        let undo = "POST /v1/actions/\(try #require(store.lastAction?.records.first).id)/undo"
        server.failOnce(undo, with: .error("not_found", "No such action", status: 404))
        #expect(await store.undoNewest() == .action)
        #expect(store.undoneStep?.outcome == .tooLate && store.problem == nil)
        #expect(await store.undoNewest() == .action)
        #expect(store.undoneStep?.threadIDs == ["thr_1"])
        #expect(await store.undoNewest() == .nothing)
    }

    @Test func thoseTheMailboxRefusedAreLeftOut() async throws {
        let server = SampleServer(.many(3), bulk: true)
        let store = try await archived(server)
        var refused = try #require(store.lastAction?.records.first { $0.threadId == "many_1" })
        refused.state = .failed
        refused.undoable = false
        refused.version += 1
        await store.receive([
            .actionRecorded(refused), .threadChanged(server.change("many_1") { $0.done = false }),
        ])
        #expect(store.offers == ["many_1"])
        await store.undoLastAction()
        #expect(store.undoneStep == nil && store.offers.count == 3)
    }

    @Test func anOlderServersAreTakenBackOneByOne() async throws {
        let server = SampleServer(.many(3))
        let store = try await archived(server)
        #expect(store.lastAction?.records.compactMap(\.batch) == [])
        await store.undoLastAction()
        #expect(store.offers.count == 3 && server.asked(Self.undo) == 0)
        #expect(server.requests.filter { $0.url?.path.hasSuffix("/undo") == true }.count == 3)
    }
}
