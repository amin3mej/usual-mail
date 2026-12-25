import Foundation
import Observation

/// The agents that may reach the person's mail, for Settings: what each may do in every inbox, changed at once, and
/// removing one. No event tells of them, so they are asked for whenever they are shown.
@MainActor
@Observable
public final class AgentList {
    /// In the order they were connected; nil until the server has said.
    public private(set) var agents: [Device]?
    /// Why they couldn't be asked for, in words; nil once they were.
    public private(set) var failure: String?
    /// Why the last thing the person asked about an agent didn't happen, by its id, until they ask again.
    public private(set) var refusals: [String: String] = [:]

    /// What the person chose for an agent that the server hasn't taken yet, by its id: a level by inbox, nil for nothing
    /// there.
    private var chosen: [String: [String: AgentLevel?]] = [:]
    /// How many things the server has changed here, so an answer it sent before one doesn't undo it.
    @ObservationIgnored private var changes = 0
    @ObservationIgnored private let store: MailStore

    public init(store: MailStore) {
        self.store = store
    }

    /// Asks for them, and for the inboxes, whose own setting says whether agents see them at all.
    public func load() async {
        for _ in 0..<3 {
            let before = changes
            do {
                async let devices = store.client.listDevices()
                async let inboxes: Void = store.loadInboxes()
                let found = try await devices.filter { $0.kind == .agent }
                await inboxes
                guard changes == before else { continue }
                (agents, failure) = (found, nil)
            } catch is CancellationError {
            } catch {
                store.report(error, quietlyIfOffline: true)
                failure = error.localizedDescription
            }
            return
        }
    }

    /// What an agent may do in each inbox, as the person last chose it. One that isn't there is one it doesn't see.
    public func levels(of agent: Device) -> [String: AgentLevel] {
        Self.levels(agent.levelsNow(in: store.lists.inboxes), with: chosen[agent.id] ?? [:])
    }

    /// Gives an agent `level` in an inbox, nil for nothing there, and leaves the rest as it is. It shows at once. What
    /// is chosen while the server is asked goes to it next, so the last choice is the one that stays. A refusal takes
    /// back what the server didn't take, and says why (`refusals`).
    public func give(_ level: AgentLevel?, to agent: Device, in inboxId: String) async {
        guard levels(of: agent)[inboxId] != level else { return }
        refusals[agent.id] = nil
        let isAsking = chosen[agent.id] != nil
        chosen[agent.id, default: [:]].updateValue(level, forKey: inboxId)
        guard !isAsking else { return }
        while let picks = chosen[agent.id] {
            refusals[agent.id] = await store.asked { _ in try await send(picks, for: agent.id) }
            let since = (chosen[agent.id] ?? [:]).filter { picks[$0.key] != .some($0.value) }
            chosen[agent.id] = refusals[agent.id] != nil || since.isEmpty ? nil : since
        }
    }

    /// The server takes an agent's levels whole, so they are asked for first: an inbox given or taken on another device
    /// since they were loaded stays as it was left there.
    private func send(_ picks: [String: AgentLevel?], for id: String) async throws {
        async let devices = store.client.listDevices()
        async let inboxes: Void = store.loadInboxes()
        let now = try await devices.first { $0.id == id }
        await inboxes
        // One that is gone meanwhile the server refuses, in its own words.
        let levels = Self.levels(now?.levelsNow(in: store.lists.inboxes) ?? [:], with: picks)
        // Choosing an inbox that is closed to agents opens it, and takes it from every other agent.
        let opens = store.lists.inboxes.contains { !$0.agentAccess && levels[$0.id] != nil }
        let agent = try await store.client.updateDevice(id: id, levels: levels)
        changes += 1
        if let index = agents?.firstIndex(where: { $0.id == id }) { agents?[index] = agent }
        if opens { await load() }
    }

    private static func levels(
        _ levels: [String: AgentLevel], with picks: [String: AgentLevel?]
    ) -> [String: AgentLevel] {
        var levels = levels
        for (inbox, level) in picks { levels[inbox] = level }
        return levels
    }

    /// Locks an agent out at once. Whether it is gone; a refusal says why (`refusals`).
    @discardableResult
    public func remove(_ agent: Device) async -> Bool {
        refusals[agent.id] = await store.asked { store in
            do {
                try await store.client.revokeDevice(id: agent.id)
            } catch let error as APIError where error.code == .notFound {
                // Already gone on the server.
            }
        }
        guard refusals[agent.id] == nil else { return false }
        changes += 1
        agents?.removeAll { $0.id == agent.id }
        return true
    }
}
