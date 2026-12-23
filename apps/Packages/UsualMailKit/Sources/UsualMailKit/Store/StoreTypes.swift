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
public struct RecentAction: Hashable, Sendable {
    public var action: ActionInput
    public var records: [ActionRecord]
    /// What the undo strip says, when the action's own words don't fit ("Unblocked." for letting a sender in from
    /// Settings' Blocked tab).
    public var words: String?

    public init(action: ActionInput, records: [ActionRecord], words: String? = nil) {
        self.action = action
        self.records = records
        self.words = words
    }
}
