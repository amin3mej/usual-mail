import Foundation
import Testing

@testable import UsualMailKit

/// Going back through what the person did, newest first (`MailStore.undoNewest`): the Mac's Z.
@MainActor
struct UndoNewestTests {
    private static let act = "POST /v1/actions"

    private func filled(_ server: SampleServer) async throws -> MailStore {
        let store = try await makeStore(server)
        await store.loadFromDisk()
        return store
    }

    private func home(_ store: MailStore) -> Set<String> { Set(store.lists.home.map(\.id)) }

    /// The server says that something changed the same part of the mail since, so `record` can't be undone any more.
    private func retire(_ record: ActionRecord, in store: MailStore) async {
        var record = record
        record.undoable = false
        record.version += 1
        await store.receive(.actionRecorded(record))
    }

    @Test func eachTimeTakesBackTheOneBefore() async throws {
        let store = try await filled(SampleServer())
        for id in ["thr_1", "thr_2", "thr_12"] { await store.perform(.done, on: [id]) }
        #expect(home(store).isDisjoint(with: ["thr_1", "thr_2", "thr_12"]))

        #expect(await store.undoNewest() == .action)
        #expect(home(store).contains("thr_12") && !home(store).contains("thr_2"))
        let first = try #require(store.undoneStep)
        #expect(first.outcome == .undone && first.threadIDs == ["thr_12"])
        #expect(first.subject == store.lists.thread(id: "thr_12")?.subject && first.subject != nil)
        #expect(store.lastAction == nil)  // the strip has nothing more to offer

        #expect(await store.undoNewest() == .action)
        #expect(home(store).contains("thr_2") && !home(store).contains("thr_1"))
        #expect(await store.undoNewest() == .action)
        #expect(home(store).contains("thr_1"))
        #expect(store.undoneStep?.threadIDs == ["thr_1"])

        // Nothing is left, and nothing more is said.
        let last = store.undoneStep
        #expect(await store.undoNewest() == .nothing)
        #expect(store.undoneStep == last)
    }

    @Test func pressedTwiceAtOnceTakesBackTwoInOrder() async throws {
        let server = SampleServer()
        let store = try await filled(server)
        await store.perform(.done, on: ["thr_1"])
        await store.perform(.done, on: ["thr_2"])
        let records = server.data.actions.suffix(2).map(\.id)
        func undone() -> [String] {
            server.requests.compactMap { $0.url?.pathComponents }.filter { $0.last == "undo" }.map { $0[$0.count - 2] }
        }
        let gate = server.hold("POST /v1/actions/\(records[1])/undo")
        let first = Task { await store.undoNewest() }
        let second = Task { await store.undoNewest() }
        try await waitUntil("the first is asked for") { undone() == [records[1]] }
        // The strip has nothing to offer from the press on, and the second waits: the server puts a mail back exactly
        // only newest first.
        #expect(store.lastAction == nil)
        try await Task.sleep(for: .milliseconds(50))
        #expect(undone() == [records[1]])
        await gate.open()
        #expect(await [first.value, second.value] == [.action, .action])
        #expect(undone() == [records[1], records[0]])
        #expect(home(store).isSuperset(of: ["thr_1", "thr_2"]))
    }

    @Test func whatIsStillOnItsWayIsWaitedForAndTakenBack() async throws {
        let server = SampleServer()
        let store = try await filled(server)
        await store.perform(.done, on: ["thr_2"])
        let gate = server.hold(Self.act)
        let done = Task { await store.perform(.done, on: ["thr_1"]) }
        try await waitUntil("thr_1 leaves Home") { !home(store).contains("thr_1") }
        let undo = Task { await store.undoNewest() }
        try await Task.sleep(for: .milliseconds(50))
        #expect(!home(store).contains("thr_2"))  // not the one before it
        await gate.open()
        await done.value
        #expect(await undo.value == .action)
        #expect(home(store).contains("thr_1") && !home(store).contains("thr_2"))
    }

    @Test func theNewestPressGoesFirstWhateverTheAnswersDo() async throws {
        let server = SampleServer()
        let store = try await filled(server)
        let gate = server.holdAnswer(Self.act)
        let slow = Task { await store.perform(.done, on: ["thr_1"]) }
        try await waitUntil("the first is with the server") { server.hasAnswered(Self.act) }
        server.state.withLock { $0.lateHolds[Self.act] = nil }
        await store.perform(.done, on: ["thr_2"])
        await gate.open()
        await slow.value
        #expect(store.lastAction?.records.map(\.threadId) == ["thr_1"])

        #expect(await store.undoNewest() == .action)
        #expect(home(store).contains("thr_2") && !home(store).contains("thr_1"))
        // The strip still offers the one it shows.
        #expect(store.lastAction?.records.map(\.threadId) == ["thr_1"])
        #expect(await store.undoNewest() == .action)
        #expect(home(store).contains("thr_1") && store.lastAction == nil)
    }

    @Test func oneActionOnSeveralMailsIsOneStep() async throws {
        let store = try await filled(SampleServer())
        await store.perform(.done, on: ["thr_1"])
        await store.perform(.done, on: ["thr_2", "thr_12"])
        #expect(await store.undoNewest() == .action)
        #expect(home(store).isSuperset(of: ["thr_2", "thr_12"]) && !home(store).contains("thr_1"))
        #expect(store.undoneStep?.subject == nil && store.undoneStep.map { Set($0.threadIDs) } == ["thr_2", "thr_12"])
    }

    @Test func theStripsUndoIsAStepToo() async throws {
        let store = try await filled(SampleServer())
        await store.perform(.done, on: ["thr_1"])
        await store.perform(.done, on: ["thr_2"])
        await store.undoLastAction()
        #expect(home(store).contains("thr_2") && store.undoneStep == nil)  // the lists show it
        #expect(await store.undoNewest() == .action)
        #expect(home(store).contains("thr_1"))
        #expect(await store.undoNewest() == .nothing)
    }

    @Test func oneOvertakenSinceSaysItIsTooLateAndIsLeftBehind() async throws {
        let server = SampleServer()
        let store = try await filled(server)
        await store.perform(.done, on: ["thr_1"])
        await store.perform(.stack(.setAside), on: ["thr_2"])
        let pinned = try #require(store.lastAction?.records.first)
        await store.perform(.unstack, on: ["thr_2"])
        await retire(pinned, in: store)

        #expect(await store.undoNewest() == .action)
        #expect(store.lists.stacks[.setAside]?.contains { $0.id == "thr_2" } == true)
        let before = server.requests.count
        #expect(await store.undoNewest() == .action)
        #expect(store.undoneStep?.outcome == .tooLate && store.undoneStep?.threadIDs == ["thr_2"])
        #expect(!server.requests.dropFirst(before).contains { $0.url?.path.hasSuffix("/undo") == true })
        #expect(!home(store).contains("thr_1"))  // nothing else is taken back in its place
        #expect(await store.undoNewest() == .action)
        #expect(home(store).contains("thr_1"))
    }

    @Test func oneTheServerCallsTooLateIsLeftBehindToo() async throws {
        let server = SampleServer()
        let store = try await filled(server)
        await store.perform(.done, on: ["thr_1"])
        let record = try #require(store.lastAction?.records.first)
        server.failOnce("POST /v1/actions/\(record.id)/undo", with: .error("conflict", "Too late", status: 409))
        #expect(await store.undoNewest() == .action)
        #expect(store.undoneStep?.outcome == .tooLate && !home(store).contains("thr_1"))
        #expect(await store.undoNewest() == .nothing)
    }

    @Test func oneTakenBackElsewhereIsPassedOver() async throws {
        let store = try await filled(SampleServer())
        await store.perform(.done, on: ["thr_1"])
        await store.perform(.done, on: ["thr_2"])
        var elsewhere = try #require(store.lastAction?.records.first)
        elsewhere.state = .undone
        elsewhere.undoable = false
        elsewhere.version += 1
        await store.receive(.actionRecorded(elsewhere))
        #expect(await store.undoNewest() == .action)
        #expect(home(store).contains("thr_1") && store.undoneStep?.threadIDs == ["thr_1"])
    }

    @Test func oneTheServerCouldNotBeAskedForStaysToTryAgain() async throws {
        let server = SampleServer()
        let store = try await filled(server)
        await store.perform(.done, on: ["thr_1", "thr_2"])
        await store.perform(.done, on: ["thr_12"])
        await store.undoLastAction()
        let records = server.data.actions.filter { $0.threadId == "thr_2" && $0.state == .applied }
        let record = try #require(records.last)
        server.failOnce("POST /v1/actions/\(record.id)/undo", with: .error("internal", "Bad gateway", status: 502))
        #expect(await store.undoNewest() == .action)
        #expect(store.undoneStep?.outcome == .failed && store.undoneStep?.threadIDs == ["thr_2"])
        #expect(home(store).contains("thr_1") && !home(store).contains("thr_2"))
        #expect(await store.undoNewest() == .action)
        #expect(store.undoneStep?.outcome == .undone && home(store).contains("thr_2"))
        #expect(await store.undoNewest() == .nothing)
    }

    @Test func theStripsUndoSaysWhenItCouldNot() async throws {
        let server = SampleServer()
        let store = try await filled(server)
        await store.perform(.done, on: ["thr_1"])
        await store.perform(.done, on: ["thr_2"])
        let undo = "POST /v1/actions/\(try #require(store.lastAction?.records.first).id)/undo"
        server.failOnce(undo, with: .error("internal", "Bad gateway", status: 502))
        await store.undoLastAction()
        #expect(store.undoneStep?.outcome == .failed && store.ownActions.count == 2)
        // Tried again, and refused: a step nobody can take is no step.
        server.failOnce(undo, with: .error("conflict", "Too late", status: 409))
        #expect(await store.undoNewest() == .action)
        #expect(store.undoneStep?.outcome == .tooLate && !home(store).contains("thr_2"))
        #expect(await store.undoNewest() == .action)
        #expect(home(store).contains("thr_1"))
    }

    @Test func oneTheStripCouldNotTakeBackIsNoStep() async throws {
        let server = SampleServer()
        let store = try await filled(server)
        await store.perform(.done, on: ["thr_1"])
        let undo = "POST /v1/actions/\(try #require(store.lastAction?.records.first).id)/undo"
        server.failOnce(undo, with: .error("conflict", "Too late", status: 409))
        await store.undoLastAction()
        #expect(store.undoneStep?.outcome == .tooLate)
        #expect(await store.undoNewest() == .nothing)
    }

    @Test func anActionUndoneByItselfIsNoStepAnyMore() async throws {
        let store = try await filled(SampleServer())
        await store.perform(.done, on: ["thr_1"])
        await store.perform(.done, on: ["thr_2", "thr_12"])
        let records = try #require(store.lastAction?.records)
        await store.undo(records[0])
        #expect(store.lastAction?.records.map(\.threadId) == [records[1].threadId])
        #expect(await store.undoNewest() == .action)
        #expect(store.undoneStep?.threadIDs == [records[1].threadId])
        #expect(await store.undoNewest() == .action)
        #expect(store.undoneStep?.threadIDs == ["thr_1"])
    }

    @Test func onlyWhatThePersonDidCounts() async throws {
        let store = try await filled(SampleServer())
        await store.perform(.done, on: ["thr_1"])
        #expect(store.lists.thread(id: "thr_2")?.unread == true)
        await store.markRead(opening: ["thr_2"])  // the app's own, from opening it
        await store.perform(.read, on: ["thr_2"])  // changes nothing, so there is nothing to take back
        #expect(store.lastAction == nil)
        #expect(await store.undoNewest() == .action)
        #expect(home(store).contains("thr_1"))
        #expect(await store.undoNewest() == .nothing)
        #expect(store.lists.thread(id: "thr_2")?.unread == false)
    }

    @Test func itGoesTwentyStepsBack() async throws {
        let store = try await filled(SampleServer())
        for step in 0..<25 { await store.perform(step.isMultiple(of: 2) ? .read : .unread, on: ["thr_2"]) }
        #expect(store.ownActions.count == MailStore.undoDepth)
        #expect(store.ownActions.last?.recent == store.lastAction)
    }

    @Test func aMailJustSentIsTakenBackFirst() async throws {
        let server = SampleServer()
        let store = try await composingStore(server)
        await store.perform(.done, on: ["thr_1"])
        let model = await composer(.reply(threadId: "thr_7"), store)
        model.body = "Thank you!"
        #expect(await model.send())
        let id = try #require(store.shownOutgoing?.id)
        guard case .mail(let draft) = await store.undoNewest() else {
            Issue.record("the mail wasn't taken back")
            return
        }
        #expect(draft.id == id && draft.state == .draft && store.outgoing.isEmpty)
        #expect(!home(store).contains("thr_1"))
        #expect(await store.undoNewest() == .action)
        #expect(home(store).contains("thr_1"))
    }

    @Test func aMailThatHasGoneIsNotSkippedForAnOlderStep() async throws {
        let server = SampleServer()
        let store = try await composingStore(server)
        await store.perform(.done, on: ["thr_1"])
        let model = await composer(.reply(threadId: "thr_7"), store)
        model.body = "Thank you!"
        #expect(await model.send())
        let id = try #require(store.shownOutgoing?.id)
        // Its time is over by this Mac's clock, before the server says so.
        let before = server.requests.count
        store.outgoing[0].state = .held(until: store.now)
        #expect(await store.undoNewest() == .nothing && server.requests.count == before)
        await store.receive(.draftChanged(server.letGo(id)))
        #expect(await store.undoNewest() == .nothing && !home(store).contains("thr_1"))
        // Something done after it comes first again; and once its strip is gone, so does what was done before it.
        await store.perform(.done, on: ["thr_2"])
        #expect(await store.undoNewest() == .action && home(store).contains("thr_2"))
        store.forgetOutgoing(id)
        #expect(await store.undoNewest() == .action && home(store).contains("thr_1"))
    }

    @Test func aMailThatFailedDoesNotStandInTheWay() async throws {
        let server = SampleServer()
        server.state.withLock { $0.sendRefusal = "The mail server refused it." }
        let store = try await composingStore(server)
        await store.perform(.done, on: ["thr_1"])
        let model = await composer(.reply(threadId: "thr_7"), store)
        model.body = "Thank you!"
        await model.send()
        let id = try #require(store.shownOutgoing?.id)
        await store.receive(.draftChanged(server.letGo(id)))
        #expect(await store.undoNewest() == .action && home(store).contains("thr_1"))
    }
}
