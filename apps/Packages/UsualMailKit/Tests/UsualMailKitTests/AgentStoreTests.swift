import Foundation
import Testing

@testable import UsualMailKit

private let hermes = Device(
    id: "dev_hermes", name: "Hermes", kind: .agent, inboxIds: ["inb_northwind", "inb_harbor"],
    levels: ["inb_northwind": .act, "inb_harbor": .read], createdAt: time("2026-11-02T08:00:00Z"))
private let claude = Device(
    id: "dev_claude", name: "Claude", kind: .agent, inboxIds: ["inb_northwind", "inb_personal"],
    levels: ["inb_northwind": .read, "inb_personal": .draft], app: "https://claude.ai/oauth/client.json",
    createdAt: time("2026-11-14T08:00:00Z"))

/// What each agent may do, changed by the person, and removing one (`AgentList`).
@MainActor
struct AgentListTests {
    private let path = "/v1/devices/dev_hermes"

    private func loaded(_ server: SampleServer) async throws -> (store: MailStore, list: AgentList) {
        let store = try await filledStore(server)
        let list = AgentList(store: store)
        await list.load()
        return (store, list)
    }

    private func body(_ levels: String) -> JSONValue { json(#"{"levels":\#(levels)}"#) }

    /// `work` comes back while an answer is held. If it doesn't, this fails and the test goes on to end.
    private func comesBack(_ work: @escaping @MainActor () async -> Void) async throws {
        var isBack = false
        Task {
            await work()
            isBack = true
        }
        try await waitUntil("it comes back") { isBack }
    }

    @Test func onlyAServerThatLimitsThemHasThem() async throws {
        let store = try await filledStore(SampleServer(agents: []))
        #expect(store.limitsAgents && store.assistantAddress?.connect == "https://mail.example/mcp")
        let older = try await filledStore(SampleServer(bulk: true))
        #expect(!older.limitsAgents && older.assistantAddress == nil)
        // A visitor's sample has no server.
        #expect(try await !MailStore.sample().limitsAgents)
    }

    @Test func theyAreAskedForWithTheInboxes() async throws {
        let server = SampleServer(agents: [hermes, claude])
        let store = try await filledStore(server)
        // One the device hasn't heard of, and one closed to agents meanwhile.
        server.state.withLock { state in
            state.data.inboxes[1].agentAccess = false
            state.data.inboxes[1].version += 1
        }
        let list = AgentList(store: store)
        #expect(list.agents == nil && list.failure == nil)
        await list.load()
        // Not the person's own devices.
        #expect(list.agents == [hermes, claude] && list.failure == nil)
        #expect(list.levels(of: hermes) == ["inb_northwind": .act])
        #expect(store.lists.inbox(id: "inb_harbor")?.agentAccess == false)
    }

    @Test func anInboxRemovedMeanwhileDoesNotComeBack() async throws {
        let server = SampleServer(agents: [hermes])
        let store = try await filledStore(server)
        let list = AgentList(store: store)
        let gate = server.holdAnswer("GET /v1/inboxes")
        let loading = Task { await list.load() }
        try await waitUntil("the old answer is on its way") { server.hasAnswered("GET /v1/inboxes") }
        await store.receive(.inboxRemoved(inboxId: "inb_harbor"))
        await gate.open()
        await loading.value
        #expect(store.lists.inboxes.map(\.id) == ["inb_northwind", "inb_personal"])
        #expect(list.agents == [hermes])
    }

    @Test func whenTheServerIsAwayItSaysWhyUntilItAnswers() async throws {
        let server = SampleServer(agents: [hermes])
        let store = try await filledStore(server)
        let list = AgentList(store: store)
        server.failOnce("GET /v1/devices", with: .noConnection)
        await list.load()
        #expect(list.agents == nil)
        #expect(list.failure == "Can't reach your server. This device is offline.")
        // Not over the lists: the page says it itself.
        #expect(store.problem == nil)
        await list.load()
        #expect(list.agents == [hermes] && list.failure == nil)
    }

    @Test func aLevelShowsAtOnceAndTheRestStaysAsItIs() async throws {
        let server = SampleServer(agents: [hermes, claude])
        let (_, list) = try await loaded(server)
        let gate = server.hold("PATCH \(path)")
        let giving = Task { await list.give(.draft, to: hermes, in: "inb_harbor") }
        try await waitUntil("it shows") { list.levels(of: hermes)["inb_harbor"] == .draft }
        #expect(list.levels(of: hermes)["inb_northwind"] == .act)
        #expect(server.agent("dev_hermes")?.levels == hermes.levels)
        await gate.open()
        await giving.value
        #expect(server.bodies("PATCH \(path)") == [body(#"{"inb_northwind":"act","inb_harbor":"draft"}"#)])
        let now = try #require(list.agents?.first)
        #expect(now.levels == ["inb_northwind": .act, "inb_harbor": .draft])
        #expect(list.levels(of: now) == now.levels && list.refusals.isEmpty)
        // The other one is as it was, and nothing was asked for a level it has.
        #expect(list.agents?.last == claude)
        await list.give(.draft, to: now, in: "inb_harbor")
        #expect(server.asked("PATCH \(path)") == 1)
    }

    @Test func nothingLeavesTheInboxOut() async throws {
        let server = SampleServer(agents: [hermes])
        let (_, list) = try await loaded(server)
        await list.give(nil, to: hermes, in: "inb_harbor")
        #expect(server.bodies("PATCH \(path)") == [body(#"{"inb_northwind":"act"}"#)])
        let now = try #require(list.agents?.first)
        #expect(now.inboxIds == ["inb_northwind"] && list.levels(of: now) == ["inb_northwind": .act])
        await list.give(nil, to: now, in: "inb_northwind")
        #expect(server.bodies("PATCH \(path)").last == body("{}"))
        #expect(list.levels(of: try #require(list.agents?.first)) == [:])
    }

    @Test func whatIsChosenMeanwhileGoesNextAndTheLastChoiceStays() async throws {
        let server = SampleServer(agents: [hermes])
        let (_, list) = try await loaded(server)
        let gate = server.hold("PATCH \(path)")
        let first = Task { await list.give(.read, to: hermes, in: "inb_northwind") }
        try await waitUntil("the first is asked for") { server.asked("PATCH \(path)") == 1 }
        // The first call sends these on.
        try await comesBack { await list.give(.draft, to: hermes, in: "inb_personal") }
        try await comesBack { await list.give(.act, to: hermes, in: "inb_personal") }
        #expect(server.asked("PATCH \(path)") == 1)
        #expect(
            list.levels(of: hermes) == ["inb_northwind": .read, "inb_harbor": .read, "inb_personal": .act])
        await gate.open()
        await first.value
        #expect(
            server.bodies("PATCH \(path)") == [
                body(#"{"inb_northwind":"read","inb_harbor":"read"}"#),
                body(#"{"inb_northwind":"read","inb_harbor":"read","inb_personal":"act"}"#),
            ])
        let now = try #require(list.agents?.first)
        #expect(now == server.agent("dev_hermes"))
        #expect(list.levels(of: now) == ["inb_northwind": .read, "inb_harbor": .read, "inb_personal": .act])
    }

    /// The server takes the whole map, and this device may have loaded its own long ago.
    @Test func whatAnotherDeviceChangedMeanwhileStays() async throws {
        let server = SampleServer(agents: [hermes, claude])
        let (_, list) = try await loaded(server)
        // Taken away, and another given, on the phone.
        server.state.withLock { state in
            state.agents.devices[0].inboxIds = ["inb_harbor", "inb_personal"]
            state.agents.devices[0].levels = ["inb_harbor": .read, "inb_personal": .draft]
        }
        await list.give(.draft, to: hermes, in: "inb_harbor")
        #expect(server.bodies("PATCH \(path)") == [body(#"{"inb_harbor":"draft","inb_personal":"draft"}"#)])
        let now = try #require(list.agents?.first)
        #expect(list.levels(of: now) == ["inb_harbor": .draft, "inb_personal": .draft])
    }

    @Test func whatIsTakenBackMeanwhileGoesNext() async throws {
        let server = SampleServer(agents: [hermes])
        let (_, list) = try await loaded(server)
        let gate = server.hold("PATCH \(path)")
        let first = Task { await list.give(nil, to: hermes, in: "inb_northwind") }
        try await waitUntil("it is asked for") { server.asked("PATCH \(path)") == 1 }
        #expect(list.levels(of: hermes) == ["inb_harbor": .read])
        try await comesBack { await list.give(.act, to: hermes, in: "inb_northwind") }
        #expect(list.levels(of: hermes) == hermes.levels)
        await gate.open()
        await first.value
        #expect(server.agent("dev_hermes")?.levels == hermes.levels && server.asked("PATCH \(path)") == 2)
    }

    /// An agent as it was can't be known, so nothing is given to it on a guess.
    @Test func whenItCannotAskHowItStandsItChangesNothing() async throws {
        let server = SampleServer(agents: [hermes])
        let (_, list) = try await loaded(server)
        server.failOnce("GET /v1/devices", with: .noConnection)
        await list.give(.draft, to: hermes, in: "inb_harbor")
        #expect(server.asked("PATCH \(path)") == 0 && list.levels(of: hermes) == hermes.levels)
        #expect(list.refusals == ["dev_hermes": "Can't reach your server. This device is offline."])
    }

    @Test func aRefusalTakesItBackAndSaysWhy() async throws {
        let server = SampleServer(agents: [hermes, claude])
        let (_, list) = try await loaded(server)
        server.failOnce("PATCH \(path)", with: .error("not_found", "No such device", status: 404))
        let gate = server.hold("PATCH \(path)")
        let giving = Task { await list.give(.draft, to: hermes, in: "inb_harbor") }
        try await waitUntil("it is asked for") { server.asked("PATCH \(path)") == 1 }
        // Chosen on top of the refused one, so it goes with it.
        try await comesBack { await list.give(.read, to: hermes, in: "inb_northwind") }
        await gate.open()
        await giving.value
        #expect(list.levels(of: hermes) == hermes.levels && server.asked("PATCH \(path)") == 1)
        #expect(list.refusals == ["dev_hermes": "No such device"])
        // Asked again, the words leave at once, and it goes through.
        let again = server.hold("PATCH \(path)")
        let asking = Task { await list.give(.draft, to: hermes, in: "inb_harbor") }
        try await waitUntil("it is asked for again") { server.asked("PATCH \(path)") == 2 }
        #expect(list.refusals.isEmpty)
        await again.open()
        await asking.value
        #expect(list.refusals.isEmpty)
        #expect(server.agent("dev_hermes")?.levels == ["inb_northwind": .act, "inb_harbor": .draft])
    }

    @Test func givingAClosedInboxOpensItForThisOneAlone() async throws {
        let server = SampleServer(agents: [hermes, claude], closed: "inb_personal")
        let (store, list) = try await loaded(server)
        #expect(list.levels(of: claude) == ["inb_northwind": .read])
        await list.give(.read, to: hermes, in: "inb_personal")
        // Known at once, before any event says so.
        #expect(store.lists.inbox(id: "inb_personal")?.agentAccess == true)
        let (now, other) = (try #require(list.agents?.first), try #require(list.agents?.last))
        #expect(list.levels(of: now)["inb_personal"] == .read)
        #expect(other.id == "dev_claude" && list.levels(of: other) == ["inb_northwind": .read])
        #expect(other.inboxIds == ["inb_northwind"])
    }

    @Test func aClosedInboxStaysClosedWhenAnotherIsChanged() async throws {
        let server = SampleServer(agents: [hermes], closed: "inb_harbor")
        let (store, list) = try await loaded(server)
        await list.give(.read, to: hermes, in: "inb_northwind")
        #expect(server.bodies("PATCH \(path)") == [body(#"{"inb_northwind":"read"}"#)])
        #expect(store.lists.inbox(id: "inb_harbor")?.agentAccess == false)
        // No inbox opened, so nothing else changed and nothing is asked for again after it.
        #expect(server.asked("GET /v1/devices") == 2)
    }

    @Test func aListAskedForBeforeAChangeDoesNotUndoIt() async throws {
        let server = SampleServer(agents: [hermes])
        let (_, list) = try await loaded(server)
        let gate = server.holdAnswer("GET /v1/devices")
        let loading = Task { await list.load() }
        try await waitUntil("the old list is on its way") { server.answers("GET /v1/devices") == 2 }
        server.holdNoMore("GET /v1/devices")
        try await comesBack { await list.give(.act, to: hermes, in: "inb_harbor") }
        await gate.open()
        await loading.value
        #expect(list.agents?.first?.levels == ["inb_northwind": .act, "inb_harbor": .act])
    }

    @Test func aListAskedForBeforeARemovalDoesNotBringItBack() async throws {
        let server = SampleServer(agents: [hermes, claude])
        let (_, list) = try await loaded(server)
        let gate = server.holdAnswer("GET /v1/devices")
        let loading = Task { await list.load() }
        try await waitUntil("the old list is on its way") { server.answers("GET /v1/devices") == 2 }
        try await comesBack { await list.remove(hermes) }
        await gate.open()
        await loading.value
        #expect(list.agents == [claude])
    }

    @Test func removingOneLocksItOut() async throws {
        let server = SampleServer(agents: [hermes, claude])
        let (_, list) = try await loaded(server)
        #expect(await list.remove(hermes))
        #expect(list.agents == [claude] && server.agent("dev_hermes") == nil && list.refusals.isEmpty)
        // One that is gone already is as good as removed.
        server.failOnce("DELETE /v1/devices/dev_claude", with: .error("not_found", "No such device", status: 404))
        #expect(await list.remove(claude))
        #expect(list.agents == [])
    }

    @Test func oneThatCannotBeRemovedStaysAndSaysWhy() async throws {
        let server = SampleServer(agents: [hermes])
        let (_, list) = try await loaded(server)
        server.failOnce("DELETE \(path)", with: .noConnection)
        #expect(await !list.remove(hermes))
        #expect(list.agents == [hermes])
        #expect(list.refusals == ["dev_hermes": "Can't reach your server. This device is offline."])
    }
}

/// What an agent read and did, page by page (`AgentLog`).
@MainActor
struct AgentLogTests {
    private func entry(_ number: Int, at minutes: Int) -> AgentLogEntry {
        AgentLogEntry(
            id: "log_\(number)", at: time("2026-11-16T09:00:00Z").addingTimeInterval(TimeInterval(60 * minutes)),
            kind: .opened, inboxId: "inb_northwind", threadId: "thr_\(number)", subject: "Mail \(number)")
    }

    /// A server whose log for Hermes has `count` entries, the newest `log_<count>`.
    private func server(_ count: Int) -> SampleServer {
        let server = SampleServer(agents: [hermes])
        server.state.withLock { state in
            state.agents.logs["dev_hermes"] = (0..<count).map { entry(count - $0, at: count - $0) }
        }
        return server
    }

    @Test func itLoadsAPageAtATime() async throws {
        let server = server(120)
        let log = AgentLog(of: hermes, store: try await filledStore(server))
        #expect(log.entries == nil && !log.hasOlder)
        await log.load()
        #expect(log.entries?.count == 50 && log.entries?.first?.id == "log_120" && log.hasOlder)
        // Shown again, it stays where it is.
        await log.load()
        #expect(log.entries?.count == 50 && server.asked("GET /v1/devices/dev_hermes/log") == 1)
        // One done again since moves to the front, which pushes another onto the next page.
        server.state.withLock { state in
            var again = state.agents.logs["dev_hermes"]!.remove(at: 99)
            again.at = time("2026-11-16T14:00:00Z")
            state.agents.logs["dev_hermes"]!.insert(again, at: 0)
        }
        await log.loadOlder()
        #expect(log.entries?.count == 99 && log.hasOlder)
        #expect(Set((log.entries ?? []).map(\.id)).count == 99)
        await log.loadOlder()
        #expect(!log.hasOlder && log.entries?.last?.id == "log_1" && log.entries?.count == 119)
        await log.loadOlder()
        #expect(server.asked("GET /v1/devices/dev_hermes/log") == 3)
    }

    @Test func nothingReadIsAnAnswerToo() async throws {
        let log = AgentLog(of: hermes, store: try await filledStore(server(0)))
        await log.load()
        #expect(log.entries == [] && !log.hasOlder && log.failure == nil)
    }

    @Test func whenItCannotBeLoadedItSaysWhyAndKeepsWhatItHas() async throws {
        let server = server(60)
        let store = try await filledStore(server)
        let log = AgentLog(of: hermes, store: store)
        server.failOnce("GET /v1/devices/dev_hermes/log", with: .noConnection)
        await log.load()
        #expect(log.entries == nil && !log.isLoading)
        #expect(log.failure == "Can't reach your server. This device is offline." && store.problem == nil)
        await log.load()
        #expect(log.entries?.count == 50 && log.failure == nil)
        server.failOnce("GET /v1/devices/dev_hermes/log", with: .error("internal", "", status: 500))
        await log.loadOlder()
        #expect(log.entries?.count == 50 && log.hasOlder && log.failure != nil)
        await log.loadOlder()
        #expect(log.entries?.count == 60 && !log.hasOlder && log.failure == nil)
    }

    @Test func askedTwiceAtOnceItAsksOnce() async throws {
        let server = server(120)
        let log = AgentLog(of: hermes, store: try await filledStore(server))
        let gate = server.hold("GET /v1/devices/dev_hermes/log")
        let first = Task { await log.load() }
        try await waitUntil("it is asked for") { server.asked("GET /v1/devices/dev_hermes/log") == 1 }
        #expect(log.isLoading)
        var second = false
        Task {
            await log.load()
            second = true
        }
        try await waitUntil("the second ask is over") { second }
        await gate.open()
        await first.value
        #expect(server.asked("GET /v1/devices/dev_hermes/log") == 1 && log.entries?.count == 50 && !log.isLoading)
    }
}
