import Foundation

@testable import UsualMailKit

/// The stand-in server's agents with limits (docs/contract-agents.md): listed with the person's own device, given
/// levels, and each one's log. Giving one an inbox that is closed to agents opens it, and takes it from every other
/// agent.
extension SampleServer {
    struct AgentState {
        /// What `GET /v1/info` says of agents; nil makes it a server before 0.4.0.
        var info: AgentsInfo?
        var devices: [Device] = []
        /// Each agent's log, newest first.
        var logs: [String: [AgentLogEntry]] = [:]
    }

    /// A server with these agents, and with `closed` among its inboxes closed to agents.
    convenience init(agents: [Device], closed: String? = nil, connect: String? = "https://mail.example/mcp") {
        self.init()
        state.withLock { state in
            state.agents = AgentState(info: AgentsInfo(connect: connect), devices: agents)
            for index in state.data.inboxes.indices where state.data.inboxes[index].id == closed {
                state.data.inboxes[index].agentAccess = false
            }
        }
    }

    /// The agent as the server has it.
    func agent(_ id: String) -> Device? { state.withLock { $0.agents.devices.first { $0.id == id } } }

    func agentsReply(method: String, parts: [String], query: [String: String], body: Data) throws -> StubReply? {
        guard parts.count > 1, parts[1] == "devices", state.withLock({ $0.agents.info }) != nil else { return nil }
        switch (method, parts.count) {
        case ("GET", 2):
            let person = Device(id: "dev_test", name: "Test Mac", kind: .person, createdAt: data.now)
            return .json(state.withLock { [person] + $0.agents.devices })
        case ("PATCH", 3):
            struct Patch: Decodable {
                var levels: [String: AgentLevel]
            }
            return give(try MailJSON.decoder().decode(Patch.self, from: body).levels, to: parts[2])
        case ("GET", 4) where parts[3] == "log":
            let log = state.withLock { $0.agents.logs[parts[2]] ?? [] }
            return .json(paged(log, cursor: query["cursor"], limit: query["limit"].flatMap { Int($0) }))
        case ("DELETE", 3) where agent(parts[2]) != nil:
            state.withLock { state in
                state.agents.devices.removeAll { $0.id == parts[2] }
                state.revoked.append(parts[2])
            }
            return .noContent
        default: return nil
        }
    }

    private func give(_ levels: [String: AgentLevel], to id: String) -> StubReply {
        state.withLock { state in
            guard let at = state.agents.devices.firstIndex(where: { $0.id == id }) else {
                return .error("not_found", "No such device", status: 404)
            }
            for index in state.data.inboxes.indices {
                let inbox = state.data.inboxes[index]
                guard !inbox.agentAccess, levels[inbox.id] != nil else { continue }
                state.data.inboxes[index].agentAccess = true
                state.data.inboxes[index].version += 1
                for other in state.agents.devices.indices where other != at {
                    state.agents.devices[other].inboxIds?.removeAll { $0 == inbox.id }
                    state.agents.devices[other].levels?[inbox.id] = nil
                }
            }
            state.agents.devices[at].inboxIds = levels.keys.sorted()
            state.agents.devices[at].levels = levels
            return .json(state.agents.devices[at])
        }
    }
}
