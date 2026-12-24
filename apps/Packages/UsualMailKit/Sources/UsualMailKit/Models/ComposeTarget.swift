import Foundation

/// What a composer is opened for. The Mac opens a window for one, and brings that window to the front when the same is
/// asked again; each new mail is its own.
public struct ComposeTarget: Codable, Hashable, Sendable, Identifiable {
    public enum Kind: String, Codable, Hashable, Sendable {
        case new, reply, replyAll, forward, draft
    }

    public var kind: Kind
    /// A new mail's inbox. Nil: the person says which company is writing, unless there is only one.
    public var inboxId: String?
    /// The conversation of the mail being answered or passed on.
    public var threadId: String?
    /// That mail. Nil: the one an answer to the conversation answers (`ThreadDetail.answered`).
    public var messageId: String?
    /// True: the conversation's newest mail, whoever wrote it, instead (a nudge).
    public var newest: Bool?
    /// The draft to go on with.
    public var draftId: String?
    /// Tells new mails apart.
    private var key: UUID?

    public var id: Self { self }

    private init(
        kind: Kind, inboxId: String? = nil, threadId: String? = nil, messageId: String? = nil, newest: Bool? = nil,
        draftId: String? = nil, key: UUID? = nil
    ) {
        self.kind = kind
        self.inboxId = inboxId
        self.threadId = threadId
        self.messageId = messageId
        self.newest = newest
        self.draftId = draftId
        self.key = key
    }

    public static func new(inboxId: String? = nil) -> ComposeTarget {
        ComposeTarget(kind: .new, inboxId: inboxId, key: UUID())
    }

    public static func reply(threadId: String, messageId: String? = nil, all: Bool = false) -> ComposeTarget {
        ComposeTarget(kind: all ? .replyAll : .reply, threadId: threadId, messageId: messageId)
    }

    /// Asking again after an answer that hasn't come: an answer under the conversation's newest mail, the inbox's own, to
    /// everyone that went to.
    public static func nudge(threadId: String) -> ComposeTarget {
        ComposeTarget(kind: .replyAll, threadId: threadId, newest: true)
    }

    public static func forward(threadId: String, messageId: String? = nil) -> ComposeTarget {
        ComposeTarget(kind: .forward, threadId: threadId, messageId: messageId)
    }

    public static func draft(_ id: String) -> ComposeTarget {
        ComposeTarget(kind: .draft, draftId: id)
    }
}
