import Foundation

/// Whether the live connection to the server is up.
public enum ConnectionState: Hashable, Sendable {
    case connecting
    case live
    case offline(String)
}

/// Something that went wrong that the person should hear about.
public struct Problem: Identifiable, Hashable, Sendable {
    public let id = UUID()
    public let message: String

    public init(message: String) {
        self.message = message
    }
}

/// The person's last own action, which Undo reverses.
public struct RecentAction: Hashable, Sendable, Identifiable {
    /// All of a sender's mail at once: its records come as events, so there are none here.
    public struct WholeSender: Hashable, Sendable {
        public var key: SenderKey
        /// Who they are, in words.
        public var name: String
        /// What undoes it (`ActionRecord.batch`).
        public var batch: String
        /// How many mails it changed.
        public var changed: Int

        public init(key: SenderKey, name: String, batch: String, changed: Int) {
            self.key = key
            self.name = name
            self.batch = batch
            self.changed = changed
        }
    }

    public let id = UUID()
    public var action: ActionInput
    public var records: [ActionRecord]
    /// What the undo strip says, when the action's own words don't fit ("Unblocked." for letting a sender in from
    /// Settings' Blocked tab).
    public var words: String?
    public var sender: WholeSender?

    public init(
        action: ActionInput, records: [ActionRecord], words: String? = nil, sender: WholeSender? = nil
    ) {
        self.action = action
        self.records = records
        self.words = words
        self.sender = sender
    }

    /// How many mails it changed.
    public var count: Int { sender?.changed ?? records.count }

    /// Whether `record` is one of its own.
    func made(_ record: ActionRecord) -> Bool {
        if let sender { return sender.batch == record.batch }
        return records.contains { $0.id == record.id }
    }
}

/// Something the person asked for that didn't happen: the mails are as they were, which has to be said.
public struct RefusedAsk: Hashable, Sendable, Identifiable {
    public enum Reason: Hashable, Sendable {
        case offline
        /// The server refused it, in its words.
        case server(String)
        /// The mailbox refused it after the server had taken it, in the mailbox's words.
        case mailbox(String?)
        /// The mails were no longer what the person saw: a whole sentence.
        case changed(String)
    }

    /// Which ask it was, among everything the person asked for.
    public let id: Int
    public var action: ActionInput
    /// How many mails it was for.
    public var count: Int
    public var reason: Reason
    /// Who they are all from, when it was for all of a sender's mail.
    public var sender: String?
}
