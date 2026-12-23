import Foundation
// The alert itself, and how a notification shows it.
@_exported import UsualMailAlerts

// Mirrors of `core/src/alerts.ts` (docs/contract-alerts.md): what an inbox raises alerts for, the senders chosen on their
// own, and how a phone is reached.

/// When an inbox may raise alerts for people and new senders: on these days, between these times.
public struct AlertHours: Codable, Hashable, Sendable {
    /// Days of the week, 1 Monday to 7 Sunday; at least one, in order, none twice.
    public var days: [Int]
    /// "HH:MM", 24 hours.
    public var from: String
    /// "HH:MM". At or before `from` it is on the next day: 22:00 to 06:00, or 00:00 to 00:00 for whole days.
    public var to: String
    /// The IANA time zone the times are in: the person's own as they chose them.
    public var timeZone: String

    public init(days: [Int], from: String, to: String, timeZone: String) {
        self.days = days
        self.from = from
        self.to = to
        self.timeZone = timeZone
    }
}

/// What an inbox raises alerts for (`Inbox.alerts`).
public struct InboxAlerts: Codable, Hashable, Sendable {
    /// Mail a person wrote.
    public var people: Bool
    /// One-time codes and sign-in links, whatever the hours.
    public var codes: Bool
    /// The first mail of someone not let in yet, in Screening.
    public var newSenders: Bool
    /// Nil: at any time.
    public var hours: AlertHours?

    public init(people: Bool = true, codes: Bool = true, newSenders: Bool = false, hours: AlertHours? = nil) {
        self.people = people
        self.codes = codes
        self.newSenders = newSenders
        self.hours = hours
    }

    enum CodingKeys: String, CodingKey { case people, codes, newSenders, hours }

    /// As the contract writes it: no hours are `null`, not left out.
    public func encode(to encoder: any Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(people, forKey: .people)
        try c.encode(codes, forKey: .codes)
        try c.encode(newSenders, forKey: .newSenders)
        try c.encode(hours, forKey: .hours)
    }
}

/// What a person changes of it. Fields left nil are not sent and stay as they are.
public struct InboxAlertsPatch: Codable, Hashable, Sendable {
    public var people: Bool?
    public var codes: Bool?
    public var newSenders: Bool?
    /// `.some(nil)`: at any time again.
    public var hours: AlertHours??

    public init(people: Bool? = nil, codes: Bool? = nil, newSenders: Bool? = nil, hours: AlertHours?? = nil) {
        self.people = people
        self.codes = codes
        self.newSenders = newSenders
        self.hours = hours
    }

    enum CodingKeys: String, CodingKey { case people, codes, newSenders, hours }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        people = try c.decodeIfPresent(Bool.self, forKey: .people)
        codes = try c.decodeIfPresent(Bool.self, forKey: .codes)
        newSenders = try c.decodeIfPresent(Bool.self, forKey: .newSenders)
        hours = c.contains(.hours) ? .some(try c.decodeIfPresent(AlertHours.self, forKey: .hours)) : nil
    }

    public func encode(to encoder: any Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encodeIfPresent(people, forKey: .people)
        try c.encodeIfPresent(codes, forKey: .codes)
        try c.encodeIfPresent(newSenders, forKey: .newSenders)
        if let hours { try c.encode(hours, forKey: .hours) }
    }
}

/// `always`: every mail from them alerts, whatever it is and whatever the hours. `never`: none does.
public enum SenderAlerts: OpenEnum {
    case always, never
    case unknown(String)

    public static let known: [SenderAlerts] = [.always, .never]

    public var rawValue: String {
        switch self {
        case .always: "always"
        case .never: "never"
        case .unknown(let raw): raw
        }
    }
}

/// A sender the person chose for in one inbox.
public struct AlertSender: Codable, Hashable, Sendable, Identifiable {
    public var inboxId: String
    /// Lower case.
    public var address: String
    public var alerts: SenderAlerts
    /// The name on their newest mail here, if any.
    public var name: String?

    public init(inboxId: String, address: String, alerts: SenderAlerts, name: String? = nil) {
        self.inboxId = inboxId
        self.address = address
        self.alerts = alerts
        self.name = name
    }

    /// The inbox and the address, compared without case.
    public var id: SenderKey { SenderKey(inboxId: inboxId, address: address) }
}

/// `alert.sender.changed`: what was chosen for a sender, or nothing any more. The newest event wins.
public struct AlertSenderChange: Codable, Hashable, Sendable {
    public var inboxId: String
    public var address: String
    /// Nil: they follow the inbox again.
    public var sender: AlertSender?

    public init(inboxId: String, address: String, sender: AlertSender? = nil) {
        self.inboxId = inboxId
        self.address = address
        self.sender = sender
    }

    public var key: SenderKey { SenderKey(inboxId: inboxId, address: address) }
}

/// How a phone is reached: what the app gives its own server, which hands each alert, sealed with `key`, to `relay` with
/// `ticket`.
public struct PushRegistration: Codable, Hashable, Sendable {
    /// `https://` and the relay's host.
    public var relay: String
    public var ticket: String
    /// 32 bytes in base64. It never goes to the relay.
    public var key: String

    public init(relay: String, ticket: String, key: String) {
        self.relay = relay
        self.ticket = ticket
        self.key = key
    }
}

/// What the server says of a registration it is given.
public struct PushRegistered: Codable, Hashable, Sendable {
    /// Whether it had this very one already; false too for one it forgot because the relay or Apple refused it.
    public var kept: Bool

    public init(kept: Bool) {
        self.kept = kept
    }
}

/// How handing an alert to the relay went.
public enum PushResult: OpenEnum {
    /// Apple took it.
    case sent
    /// Apple no longer knows the phone.
    case gone
    /// The relay doesn't take the ticket any more.
    case refused
    /// Too many at once.
    case limited
    /// The relay couldn't be reached, or Apple didn't take it.
    case failed
    case unknown(String)

    public static let known: [PushResult] = [.sent, .gone, .refused, .limited, .failed]

    public var rawValue: String {
        switch self {
        case .sent: "sent"
        case .gone: "gone"
        case .refused: "refused"
        case .limited: "limited"
        case .failed: "failed"
        case .unknown(let raw): raw
        }
    }
}

/// How the test alert went.
public struct PushTest: Codable, Hashable, Sendable {
    public var result: PushResult
    /// What went wrong, in words, when it wasn't `sent`.
    public var detail: String?

    public init(result: PushResult, detail: String? = nil) {
        self.result = result
        self.detail = detail
    }
}
