import Foundation

// The person's own agents, with limits they can see (docs/contract-agents.md; `core/src/agents.ts`).

/// What an agent may do in an inbox, each including the one before: read its mail, leave drafts a person sends, or act
/// on its mail as far as the inbox's trust lets it. No agent sends mail, approves a proposal or throws mail away by
/// itself.
public enum AgentLevel: OpenEnum {
    case read, draft, act
    case unknown(String)

    public static let known: [AgentLevel] = [.read, .draft, .act]

    public var rawValue: String {
        switch self {
        case .read: "read"
        case .draft: "draft"
        case .act: "act"
        case .unknown(let raw): raw
        }
    }
}

extension Device {
    /// What this agent may do at this moment, by inbox: one closed to agents is closed to it, whatever it was given.
    /// The map to start from when the person changes something in it, since writing a level opens the inbox (core's
    /// `agentLevelsNow`).
    public func levelsNow(in inboxes: [Inbox]) -> [String: AgentLevel] {
        let given = Set(inboxIds ?? [])
        let open = inboxes.filter { $0.agentAccess && given.contains($0.id) }
        return Dictionary(uniqueKeysWithValues: open.map { ($0.id, levels?[$0.id] ?? .act) })
    }

    /// Where an assistant that signed in is from: "claude.ai", the host of the document it is known by. Nil for an
    /// agent with a token.
    public var signedInFrom: String? {
        guard let url = app.flatMap(URL.init(string:)), let host = url.host() else { return nil }
        return url.port.map { "\(host):\($0)" } ?? host
    }
}

/// `ServerInfo.agents`: what this server can do for agents.
public struct AgentsInfo: Codable, Hashable, Sendable {
    /// The address to give an assistant that signs in, such as Claude or ChatGPT. With `https` it is the server's
    /// public address; with `http` it works only for an app on the server's own computer, which is where this app then
    /// runs too. Nil when the server has no address an assistant can sign in at.
    public var connect: String?

    public init(connect: String? = nil) {
        self.connect = connect
    }

    /// Whether any assistant can sign in there, Claude and ChatGPT included, which come from the internet.
    public var isPublic: Bool { connect?.hasPrefix("https://") == true }
}

/// What an agent did, in its log: reading (`listed` to `followed`), then doing.
public enum AgentLogKind: OpenEnum {
    case listed, searched, opened, file, followed
    case drafted, undrafted, acted, proposed, undid, rule, guide, brief
    case unknown(String)

    public static let known: [AgentLogKind] = [
        .listed, .searched, .opened, .file, .followed,
        .drafted, .undrafted, .acted, .proposed, .undid, .rule, .guide, .brief,
    ]

    public var rawValue: String {
        switch self {
        case .listed: "listed"
        case .searched: "searched"
        case .opened: "opened"
        case .file: "file"
        case .followed: "followed"
        case .drafted: "drafted"
        case .undrafted: "undrafted"
        case .acted: "acted"
        case .proposed: "proposed"
        case .undid: "undid"
        case .rule: "rule"
        case .guide: "guide"
        case .brief: "brief"
        case .unknown(let raw): raw
        }
    }
}

/// One line of an agent's log: what it read, or what it did. `AgentWords.log` words it.
public struct AgentLogEntry: Codable, Hashable, Sendable, Identifiable {
    public var id: String
    /// When. For the same thing done again in the same hour of the clock, one line with the last time.
    public var at: Date
    public var kind: AgentLogKind
    /// Nil for a list or a search across several.
    public var inboxId: String?
    public var threadId: String?
    /// The thread's subject as it is now; nil once the server no longer has the thread.
    public var subject: String?
    /// What it was about, by kind: the list, what it searched for, the file's name, the draft's subject, the action,
    /// the rule's text.
    public var words: String?
    /// How many mails a list or a search gave it, or an action was for; for the rest, how many times it did this in
    /// that hour.
    public var count: Int

    public init(
        id: String, at: Date, kind: AgentLogKind, inboxId: String? = nil, threadId: String? = nil,
        subject: String? = nil, words: String? = nil, count: Int = 1
    ) {
        self.id = id
        self.at = at
        self.kind = kind
        self.inboxId = inboxId
        self.threadId = threadId
        self.subject = subject
        self.words = words
        self.count = count
    }

    /// Days a server keeps one.
    public static let days = 90
}
