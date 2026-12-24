import Foundation

// The person's own agents (docs/contract-agents.md): `updateDevice` and `agentLog` in `core/src/api.ts`. Both are a
// person's: an agent's token is answered `needs_person`. Listing and removing them is in APIClient+Routes.swift, with
// every other device.

extension APIClient {
    /// `PATCH /v1/devices/:id`: what an agent may do from its next request on. `levels` is the whole map: an inbox left
    /// out is one it no longer sees, and one closed to agents is opened, for this agent alone.
    public func updateDevice(id: String, levels: [String: AgentLevel]) async throws -> Device {
        struct Body: Encodable {
            var levels: [String: AgentLevel]
        }
        return try await send(request(.patch, "/v1/devices/\(Self.segment(id))", body: Body(levels: levels)))
    }

    /// `GET /v1/devices/:id/log`: what an agent read and did, newest first, also for one that was removed.
    public func agentLog(id: String, cursor: String? = nil, limit: Int? = nil) async throws -> Page<AgentLogEntry> {
        let page = Self.listQuery(ListQuery(cursor: cursor, limit: limit))
        return try await send(request(.get, "/v1/devices/\(Self.segment(id))/log", query: page))
    }
}
