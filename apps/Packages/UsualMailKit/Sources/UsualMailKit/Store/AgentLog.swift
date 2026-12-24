import Foundation
import Observation

/// What one agent read and did, newest first, as far back as the person has looked.
@MainActor
@Observable
public final class AgentLog {
    /// Nil until the server has said.
    public private(set) var entries: [AgentLogEntry]?
    /// Whether the server has older ones.
    public private(set) var hasOlder = false
    public private(set) var isLoading = false
    /// Why the last ask failed, in words.
    public private(set) var failure: String?

    @ObservationIgnored private var cursor: String?
    @ObservationIgnored private let agentId: String
    @ObservationIgnored private let store: MailStore

    static let pageSize = 50

    public init(of agent: Device, store: MailStore) {
        agentId = agent.id
        self.store = store
    }

    /// Loads the newest, unless it has them.
    public func load() async {
        if entries == nil { await fetch() }
    }

    /// Loads the next older ones.
    public func loadOlder() async {
        if hasOlder { await fetch() }
    }

    private func fetch() async {
        guard !isLoading else { return }
        isLoading = true
        failure = nil
        defer { isLoading = false }
        do {
            let page = try await store.client.agentLog(id: agentId, cursor: cursor, limit: Self.pageSize)
            // One done again since moved to the front of the server's log, and may be on a second page too.
            let shown = Set((entries ?? []).map(\.id))
            entries = (entries ?? []) + page.items.filter { !shown.contains($0.id) }
            cursor = page.nextCursor
            hasOlder = page.nextCursor != nil
        } catch is CancellationError {
        } catch {
            store.report(error, quietlyIfOffline: true)
            failure = error.localizedDescription
        }
    }
}
