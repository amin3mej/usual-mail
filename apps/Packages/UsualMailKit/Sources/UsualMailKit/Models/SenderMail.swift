import Foundation

// One sender's mail as a whole (docs/contract-senders.md, `core/src/senders.ts`): how much somebody has sent an inbox,
// and one action for all of it.

/// Whether an inbox lets a sender in.
public enum SenderStanding: OpenEnum {
    /// Nobody has decided about a `new` one, so their mail is screened.
    case letIn, blocked, new
    case unknown(String)

    public static let known: [SenderStanding] = [.letIn, .blocked, .new]

    public var rawValue: String {
        switch self {
        case .letIn: "let_in"
        case .blocked: "blocked"
        case .new: "new"
        case .unknown(let raw): raw
        }
    }
}

/// A sender and the threads they began in one inbox, trashed ones left out. Counted from what the server holds: mail
/// older than the inbox's first sync isn't in it.
public struct SenderMail: Codable, Hashable, Sendable {
    public var inboxId: String
    /// Lower case.
    public var address: String
    /// The name their newest mail gives.
    public var name: String?
    public var avatar: SenderPicture?
    public var standing: SenderStanding
    public var threads: Int
    /// Of `threads`, those that aren't done.
    public var open: Int
    /// Of `threads`, those that are unread.
    public var unread: Int
    /// How many messages they wrote in them.
    public var messages: Int
    /// Their first and their newest message in them; nil when the server holds none.
    public var firstAt: Date?
    public var lastAt: Date?
    /// How asking them to stop stands, once the person asked.
    public var unsubscribe: Unsubscribe?

    public init(
        inboxId: String, address: String, name: String? = nil, avatar: SenderPicture? = nil,
        standing: SenderStanding, threads: Int = 0, open: Int = 0, unread: Int = 0, messages: Int = 0,
        firstAt: Date? = nil, lastAt: Date? = nil, unsubscribe: Unsubscribe? = nil
    ) {
        self.inboxId = inboxId
        self.address = address
        self.name = name
        self.avatar = avatar
        self.standing = standing
        self.threads = threads
        self.open = open
        self.unread = unread
        self.messages = messages
        self.firstAt = firstAt
        self.lastAt = lastAt
        self.unsubscribe = unsubscribe
    }

    public var key: SenderKey { SenderKey(inboxId: inboxId, address: address) }
}

/// What can be done to all of a sender's mail at once.
public enum SenderAction: String, CaseIterable, Sendable {
    case done, read, trash

    public var action: ActionInput {
        switch self {
        case .done: .done
        case .read: .read
        case .trash: .trash
        }
    }

    /// Whether it changes a thread that is as this one: the server leaves the others alone.
    func changes(_ thread: MailThread) -> Bool {
        switch self {
        case .done: !thread.done
        case .read: thread.unread
        case .trash: !thread.trashed
        }
    }
}

/// What came of an action on all of a sender's mail. The threads and their records come as events.
public struct SenderActResult: Codable, Hashable, Sendable {
    /// The records' `ActionRecord.batch`; nil when nothing changed.
    public var batch: String?
    public var changed: Int
    /// The sender as they are now.
    public var sender: SenderMail

    public init(batch: String? = nil, changed: Int, sender: SenderMail) {
        self.batch = batch
        self.changed = changed
        self.sender = sender
    }
}

/// What came of undoing a batch. The threads and their records come as events.
public struct UndoBatchResult: Codable, Hashable, Sendable {
    /// How many of its actions were taken back.
    public var undone: Int
    /// The threads left as they are: something changed them since, or they are gone from the mailbox.
    public var left: [String]

    public init(undone: Int, left: [String] = []) {
        self.undone = undone
        self.left = left
    }
}
