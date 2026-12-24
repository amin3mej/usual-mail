import Foundation

/// The person's own agents (docs/contract-agents.md): what each may do in every inbox, what it read and did
/// (`AgentList`, `AgentLog`), and connecting an assistant such as Claude or ChatGPT, which signs in by itself at
/// `assistantAddress`.
extension MailStore {
    /// Whether this server lets a person set what an agent may do and see what it did, since 0.4.0.
    public var limitsAgents: Bool { serverInfo?.agents != nil }

    /// The address to give an assistant that signs in.
    public var assistantAddress: AgentsInfo? { serverInfo?.agents }

    /// Takes the server's word on the inboxes this device has. Which there are is for the events and a refresh to say.
    func loadInboxes() async {
        guard let inboxes = try? await client.listInboxes() else { return }
        await write(RefreshKeep()) { try $0.update(inboxes: inboxes) }
        await reloadLists()
    }
}
