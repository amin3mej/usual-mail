import Foundation
import Testing

@testable import UsualMailKit

/// The person's agents as core has them (docs/contract-agents.md; `core/src/agents.ts`).
struct AgentModelTests {
    @Test func anAgentDecodesAsCoreHasIt() throws {
        let text = #"""
            {"id":"dev_2","name":"Claude","kind":"agent","inboxIds":["inb_1","inb_2","inb_3"],
             "levels":{"inb_1":"read","inb_2":"draft","inb_3":"send"},"app":"https://claude.ai/oauth/client.json",
             "createdAt":"2026-11-14T08:00:00Z"}
            """#
        let agent = try MailJSON.decoder().decode(Device.self, from: Data(text.utf8))
        // A level of a newer server's stays what it is, and goes back as it came.
        #expect(agent.levels == ["inb_1": .read, "inb_2": .draft, "inb_3": .unknown("send")])
        #expect(try encodedJSON(agent) == json(text))
        #expect(agent.signedInFrom == "claude.ai")

        let older = try MailJSON.decoder().decode(
            Device.self,
            from: Data(
                #"{"id":"dev_1","name":"Hermes","kind":"agent","inboxIds":["inb_1"],"createdAt":"2026-11-14T08:00:00Z"}"#
                    .utf8))
        #expect(older.levels == nil && older.app == nil && older.signedInFrom == nil)
    }

    @Test func itIsFromTheHostOfItsDocument() {
        func from(_ app: String?) -> String? {
            Device(id: "dev_1", name: "Claude", kind: .agent, app: app, createdAt: .now).signedInFrom
        }
        #expect(from("https://chatgpt.com/oauth/abc/client.json") == "chatgpt.com")
        #expect(from("https://assistant.example:8443/client.json") == "assistant.example:8443")
        #expect(from(nil) == nil && from("not an address") == nil)
    }

    @Test func whatItMayDoNowLeavesOutWhatIsClosed() {
        var inboxes = SampleData.bundled.inboxes
        let ids = inboxes.map(\.id)
        #expect(ids == ["inb_northwind", "inb_harbor", "inb_personal"])
        var agent = Device(
            id: "dev_1", name: "Claude", kind: .agent, inboxIds: ["inb_northwind", "inb_harbor", "inb_gone"],
            levels: ["inb_northwind": .read, "inb_harbor": .draft, "inb_gone": .act], createdAt: .now)
        #expect(agent.levelsNow(in: inboxes) == ["inb_northwind": .read, "inb_harbor": .draft])
        inboxes[1].agentAccess = false
        #expect(agent.levelsNow(in: inboxes) == ["inb_northwind": .read])
        // Without a level, as before there were any, it acts.
        agent.levels = ["inb_harbor": .read]
        #expect(agent.levelsNow(in: inboxes) == ["inb_northwind": .act])
        agent.levels = nil
        inboxes[1].agentAccess = true
        #expect(agent.levelsNow(in: inboxes) == ["inb_northwind": .act, "inb_harbor": .act])
        agent.inboxIds = nil
        #expect(agent.levelsNow(in: inboxes) == [:])
    }

    @Test func theServerSaysWhereAnAssistantSignsIn() throws {
        func info(_ more: String) throws -> ServerInfo {
            let text = #"{"name":"usual-mail","version":"0.4.0","apiVersion":1\#(more)}"#
            return try MailJSON.decoder().decode(ServerInfo.self, from: Data(text.utf8))
        }
        #expect(try info("").agents == nil)
        let nowhere = try #require(try info(#","agents":{}"#).agents)
        #expect(nowhere.connect == nil && !nowhere.isPublic)
        let here = try #require(try info(#","agents":{"connect":"http://localhost:8484/mcp"}"#).agents)
        #expect(here.connect == "http://localhost:8484/mcp" && !here.isPublic)
        #expect(try info(#","agents":{"connect":"https://mail.example/mcp"}"#).agents?.isPublic == true)
    }

    @Test func aMailSaysThatNoAgentSeesIt() throws {
        let kept = SampleData.bundled.threads.filter { $0.keptFromAgents == true }
        #expect(kept.map(\.id) == ["thr_15"])
        #expect(try encodedJSON(kept[0])["keptFromAgents"] == .bool(true))
        let other = try #require(SampleData.bundled.threads.first)
        #expect(other.keptFromAgents == nil)
        #expect(try encodedJSON(other)["keptFromAgents"] == nil)
    }

    @Test func theRoutesAsCoreNamesThem() async throws {
        let agent = Device(id: "dev/1", name: "Claude", kind: .agent, createdAt: time("2026-11-14T08:00:00Z"))
        let transport = StubTransport { request in
            request.url?.path.hasSuffix("/log") == true
                ? .json(Page<AgentLogEntry>(items: [], nextCursor: "next")) : .json(agent)
        }
        let client = APIClient(server: testServer, token: "tok_1", transport: transport)
        func sent() throws -> (line: String, body: JSONValue?) {
            let request = try #require(transport.lastRequest)
            return ("\(request.httpMethod ?? "") \(request.pathAndQuery)", request.jsonBody)
        }
        #expect(
            try await client.updateDevice(id: "dev/1", levels: ["inb_1": .read, "inb_2": .unknown("send")]) == agent)
        #expect(try sent().line == "PATCH /v1/devices/dev%2F1")
        #expect(try sent().body == json(#"{"levels":{"inb_1":"read","inb_2":"send"}}"#))
        _ = try await client.updateDevice(id: "dev_1", levels: [:])
        #expect(try sent().body == json(#"{"levels":{}}"#))

        #expect(try await client.agentLog(id: "dev/1").nextCursor == "next")
        #expect(try sent().line == "GET /v1/devices/dev%2F1/log")
        _ = try await client.agentLog(id: "dev_1", cursor: "here", limit: 50)
        let line = try sent().line
        #expect(
            line.hasPrefix("GET /v1/devices/dev_1/log?") && line.contains("cursor=here") && line.contains("limit=50"))
    }
}

/// An agent's log and levels in the words the dashboard and the command line show: core's.
struct AgentLogWordsTests {
    private struct Case: Decodable {
        var entry: AgentLogEntry
        var words: String
    }

    private static let core = SampleFreshnessTests.coreSample
        .deletingLastPathComponent()  // fixtures
        .deletingLastPathComponent()  // core

    @Test func theLogIsWordedAsCoreWordsIt() throws {
        let file = try Data(contentsOf: Self.core.appending(path: "fixtures/agent-log.json"))
        let cases = try MailJSON.decoder().decode([Case].self, from: file)
        #expect(cases.count >= 78)
        for one in cases { #expect(AgentWords.log(one.entry) == one.words, "\(one.entry.id)") }
        // The file has every kind there is, which core's own check holds it to.
        #expect(Set(cases.map(\.entry.kind)).isSuperset(of: AgentLogKind.known))
    }

    @Test func theKindsAndLevelsAreCores() throws {
        let source = try String(contentsOf: Self.core.appending(path: "src/agents.ts"), encoding: .utf8)
        func list(_ name: String) throws -> [String] {
            let line = try #require(source.split(separator: "\n").first { $0.contains("const \(name) = [") })
            return line.split(separator: "\"").enumerated().filter { $0.offset % 2 == 1 }.map { String($0.element) }
        }
        #expect(try list("AGENT_LEVELS") == AgentLevel.known.map(\.rawValue))
        #expect(
            try list("AGENT_LOG_READS") + list("AGENT_LOG_DEEDS") == AgentLogKind.known.map(\.rawValue))
        #expect(source.contains("AGENT_LOG_DAYS = \(AgentLogEntry.days);"))
    }

    @Test func theLevelsAreWordedAsCoreWordsThem() throws {
        let source = try String(contentsOf: Self.core.appending(path: "src/agent-words.ts"), encoding: .utf8)
        for level in AgentLevel.known {
            let explain = try #require(AgentWords.explain(level))
            let words = #"\#(level.rawValue): { name: "\#(AgentWords.name(level))", explain: "\#(explain)" }"#
            #expect(source.contains(words), "\(level)")
        }
        #expect(AgentWords.name(.unknown("send")) == "Send" && AgentWords.explain(.unknown("send")) == nil)
    }
}
