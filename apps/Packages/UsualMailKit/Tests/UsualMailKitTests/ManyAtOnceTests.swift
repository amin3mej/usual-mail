import Foundation
import Testing

@testable import UsualMailKit

/// One action on many mails (docs/contract.md, "Actions"): sent in parts the server takes, one step of undo, and what
/// didn't happen said.
@MainActor
struct ManyAtOnceTests {
    private static let act = "POST /v1/actions"

    private func parts(_ server: SampleServer) -> [[String]] {
        server.bodies(Self.act).map { body in
            guard case .array(let ids)? = body["threadIds"] else { return [] }
            return ids.compactMap(\.stringValue)
        }
    }

    @Test func theyGoInPartsAndShowAtOnce() async throws {
        let server = SampleServer(.many(450), bulk: true)
        let store = try await filledStore(server)
        #expect(store.offers.count == 450)
        let ids = SampleData.manyIDs(1...450)
        let gate = server.hold(Self.act)
        let archiving = Task { await store.perform(.done, on: ids + ["many_1"]) }
        try await waitUntil("all of them are gone from Reads") { store.offers.isEmpty }
        #expect(store.lastAction == nil)
        await gate.open()
        await archiving.value

        // Each once, in order, at most as many at a time as the server takes.
        #expect(parts(server).map(\.count) == [200, 200, 50])
        #expect(parts(server).flatMap(\.self) == ids)
        #expect(server.data.threads.filter { $0.id.hasPrefix("many_") && $0.done }.count == 450)
        #expect(store.offers.isEmpty && store.refusedAsk == nil)
        #expect(store.lastAction?.count == 450 && store.ownActions.count == 1)
    }

    @Test func theyAreOneStepOfUndo() async throws {
        let server = SampleServer(.many(450), bulk: true)
        let store = try await filledStore(server)
        await store.perform(.done, on: ["thr_1"])
        await store.perform(.done, on: SampleData.manyIDs(1...450))
        #expect(await store.undoNewest() == .action)
        #expect(store.undoneStep?.outcome == .undone && store.undoneStep?.count == 450)
        #expect(store.offers.count == 450)
        // One request for each part, none for a single mail.
        #expect(server.asked("POST /v1/actions/undo") == 3)
        #expect(server.data.threads.allSatisfy { !$0.id.hasPrefix("many_") || !$0.done })
        #expect(!store.lists.home.contains { $0.id == "thr_1" })
    }

    @Test func whatWentThroughStandsWhenALaterPartDoesNot() async throws {
        let server = SampleServer(.many(450), bulk: true)
        let store = try await filledStore(server)
        server.failOnce(Self.act, with: .noConnection, after: 1)
        await store.perform(.done, on: SampleData.manyIDs(1...450))

        // The first part is done here and there, and can be undone; the rest is back, and no more was tried.
        #expect(server.asked(Self.act) == 2)
        #expect(store.offers == Set(SampleData.manyIDs(201...450)))
        #expect(store.lastAction?.count == 200)
        let refused = try #require(store.refusedAsk)
        #expect(refused.count == 250 && refused.reason == .offline && refused.action == .done)
        #expect(refused.sender == nil)
        await store.undoLastAction()
        #expect(store.offers.count == 450)
        #expect(server.data.threads.allSatisfy { !$0.id.hasPrefix("many_") || !$0.done })
    }

    @Test func aRefusalIsSaidOnceForEachAsk() async throws {
        let server = SampleServer(.many(3), bulk: true)
        let store = try await filledStore(server)
        server.failOnce(Self.act, with: .noConnection)
        await store.perform(.trash, on: ["many_1"])
        let first = try #require(store.refusedAsk)
        #expect(first.action == .trash && first.count == 1 && first.reason == .offline)
        #expect(store.offers.count == 3 && store.lastAction == nil)

        server.failOnce(Self.act, with: .error("internal", "The server is out of space.", status: 500))
        await store.perform(.trash, on: ["many_1", "many_2"])
        let second = try #require(store.refusedAsk)
        #expect(second.id != first.id && second.count == 2)
        #expect(second.reason == .server("The server is out of space."))

        // The server's words for a mail gone meanwhile name an id; the caller's don't.
        server.failOnce(Self.act, with: .error("conflict", "thr_x is in the trash", status: 409))
        await store.perform(.done, on: ["many_1", "many_2"], refusedWords: "These mails changed meanwhile.")
        #expect(store.refusedAsk?.reason == .changed("These mails changed meanwhile."))
        server.failOnce(Self.act, with: .error("conflict", "It is on its way already.", status: 409))
        await store.perform(.done, on: ["many_1"])
        #expect(store.refusedAsk?.reason == .server("It is on its way already."))
    }

    @Test func whatWasDoneBeforeCanStillBeUndoneAfterARefusal() async throws {
        let server = SampleServer(.many(3), bulk: true)
        let store = try await filledStore(server)
        await store.perform(.done, on: ["thr_1"])
        server.failOnce(Self.act, with: .noConnection)
        await store.perform(.done, on: ["many_1", "many_2"])
        #expect(store.lastAction?.records.map(\.threadId) == ["thr_1"])
        // An action the server took that changed nothing is the last one all the same.
        await store.perform(.done, on: ["thr_1"])
        #expect(store.refusedAsk?.count == 2 && store.lastAction?.records.isEmpty != false)
    }

    @Test func aRefusedDecisionCountsTheMailsItWasAskedOf() async throws {
        let server = SampleServer(.many(3), bulk: true)
        let store = try await filledStore(server)
        let gate = server.hold(Self.act)
        server.failOnce(Self.act, with: .noConnection)
        let blocking = Task { await store.perform(.blockSender, on: ["many_1"]) }
        // It shows on all three of theirs.
        try await waitUntil("their mail is gone from Reads") { store.offers.isEmpty }
        await gate.open()
        await blocking.value
        #expect(store.offers.count == 3 && store.refusedAsk?.count == 1)
    }

    @Test func whatTheAppDoesByItselfIsRefusedQuietly() async throws {
        let server = SampleServer(.many(2), bulk: true)
        let store = try await filledStore(server)
        server.failOnce(Self.act, with: .noConnection)
        await store.markRead(opening: ["many_1", "many_2"])
        #expect(store.refusedAsk == nil && store.problem == nil)
        #expect(store.lists.thread(id: "many_1")?.unread == true)
        // Nor is a device that was signed out told what its last action was.
        server.failOnce(Self.act, with: .error("unauthorized", "Pair again", status: 401))
        await store.perform(.done, on: ["many_1"])
        #expect(store.refusedAsk == nil)
    }

    @Test func aMailTheServerNoLongerHasMakesTheCopyCatchUp() async throws {
        let server = SampleServer(.many(2), bulk: true)
        let store = try await filledStore(server)
        server.state.withLock { state in state.data.threads.removeAll { $0.id == "many_2" } }
        server.failOnce(Self.act, with: .error("not_found", "No thread many_2", status: 404))
        await store.perform(.done, on: ["many_1", "many_2"])
        try await waitUntil("the copy has caught up") { store.offers == ["many_1"] && !store.isRefreshing }
        #expect(store.refusedAsk?.count == 2)
    }

    @Test func ofSeveralThoseGoneMeanwhileAreLeftAsTheyAre() async throws {
        let server = SampleServer(.many(3), bulk: true)
        let store = try await filledStore(server)
        _ = server.change("many_2") { $0.trashed = true }
        await store.perform(.done, on: SampleData.manyIDs(1...3))
        #expect(store.refusedAsk == nil && store.lastAction?.count == 2)
        // The answer has every named thread as it is, the trashed one too.
        #expect(store.offers.isEmpty && store.lists.thread(id: "many_2") == nil)
        #expect(server.thread("many_2")?.done == false)
    }

    @Test func lettingInSeveralAsksForEachAndShowsOnAllOfTheirs() async throws {
        var data = SampleData.many(3)
        for index in data.threads.indices where data.threads[index].id.hasPrefix("many_") {
            data.threads[index].screened = true
        }
        let server = SampleServer(data, bulk: true)
        let store = try await filledStore(server)
        #expect(store.lists.screening.count == 4)
        let gate = server.hold(Self.act)
        let letting = Task { await store.perform(.allowSender, on: ["many_1", "thr_5"]) }
        try await waitUntil("nothing waits in Screening") { store.lists.screening.isEmpty }
        await gate.open()
        await letting.value
        #expect(parts(server) == [["many_1", "thr_5"]])
        #expect(store.offers.count == 3)
    }
}
