import Foundation

// Mirrors of `core/src/sending.ts` (docs/contract-sending.md): files on a draft, how a draft is sent, the addresses an
// inbox may send from, and whom to write to.

/// A file on a draft.
public struct DraftFile: Codable, Hashable, Sendable, Identifiable {
    public var id: String
    public var filename: String
    public var mimeType: String
    /// Bytes.
    public var size: Int
    /// True for a file of the mail being forwarded, which stays in the mailbox until the draft is sent. Nil for one the
    /// person added.
    public var forwarded: Bool?

    public init(id: String, filename: String, mimeType: String, size: Int, forwarded: Bool? = nil) {
        self.id = id
        self.filename = filename
        self.mimeType = mimeType
        self.size = size
        self.forwarded = forwarded
    }
}

/// How to send a draft (`POST /v1/drafts/:id/send`). Neither time: now.
public struct SendInput: Codable, Hashable, Sendable {
    /// At this time, up to a year ahead.
    public var at: Date?
    /// After this many seconds, so it can be taken back. Not with `at`.
    public var undoSeconds: Int?
    /// The person's time zone (IANA), for the date in the line over a quoted mail.
    public var tz: String?
    /// The draft's version as the person saw it: one changed since isn't sent (`conflict`).
    public var version: Int?

    public init(at: Date? = nil, undoSeconds: Int? = nil, tz: String? = nil, version: Int? = nil) {
        self.at = at
        self.undoSeconds = undoSeconds
        self.tz = tz
        self.version = version
    }

    /// How long the apps hold a send so it can be taken back (`UNDO_SEND_SECONDS` in core).
    public static let undoHold = 10
}

/// An address an inbox may send from.
public struct SendAddress: Codable, Hashable, Sendable {
    /// Lower case.
    public var email: String
    /// The name people see beside it.
    public var name: String
    public var source: SendAddressSource

    public init(email: String, name: String, source: SendAddressSource = .inbox) {
        self.email = email
        self.name = name
        self.source = source
    }
}

/// Where an address to send from comes from: the inbox's own, one the mailbox knows (Gmail's "Send mail as"), or one
/// the person added (IMAP).
public enum SendAddressSource: OpenEnum {
    case inbox, mailbox, person
    case unknown(String)

    public static let known: [SendAddressSource] = [.inbox, .mailbox, .person]

    public var rawValue: String {
        switch self {
        case .inbox: "inbox"
        case .mailbox: "mailbox"
        case .person: "person"
        case .unknown(let raw): raw
        }
    }
}

/// How an inbox sends: its addresses, the name the person chose and the signature.
public struct InboxSending: Codable, Hashable, Sendable {
    /// Where it may send from, its own address first. Never empty.
    public var addresses: [SendAddress]
    /// The name the person chose for its own address; nil takes the mailbox's.
    public var name: String?
    /// Added under every mail sent from this inbox. Plain text; empty for none.
    public var signature: String

    public init(addresses: [SendAddress], name: String? = nil, signature: String = "") {
        self.addresses = addresses
        self.name = name
        self.signature = signature
    }

    enum CodingKeys: String, CodingKey { case addresses, name, signature }

    /// As the contract writes it: a name nobody chose is `null`, not left out.
    public func encode(to encoder: any Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(addresses, forKey: .addresses)
        try c.encode(name, forKey: .name)
        try c.encode(signature, forKey: .signature)
    }
}

/// What a person may change of how an inbox sends. Fields left `nil` are not sent and stay as they are.
public struct InboxSendingPatch: Codable, Hashable, Sendable {
    /// `.some(nil)` goes back to the mailbox's own name.
    public var name: String??
    public var signature: String?
    /// IMAP only: the other addresses it may send from, replacing those added before.
    public var aliases: [Address]?

    public init(name: String?? = nil, signature: String? = nil, aliases: [Address]? = nil) {
        self.name = name
        self.signature = signature
        self.aliases = aliases
    }

    enum CodingKeys: String, CodingKey { case name, signature, aliases }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        name = c.contains(.name) ? .some(try c.decodeIfPresent(String.self, forKey: .name)) : nil
        signature = try c.decodeIfPresent(String.self, forKey: .signature)
        aliases = try c.decodeIfPresent([Address].self, forKey: .aliases)
    }

    public func encode(to encoder: any Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        if let name { try c.encode(name, forKey: .name) }
        try c.encodeIfPresent(signature, forKey: .signature)
        try c.encodeIfPresent(aliases, forKey: .aliases)
    }
}

/// What this server's sending can do (`ServerInfo.sending`). A server before 0.4.0 sends none: the app then offers no
/// writing.
public struct SendingInfo: Codable, Hashable, Sendable {
    /// The most the files of one mail may weigh together, in bytes, the forwarded mail's included.
    public var maxFilesBytes: Int

    public init(maxFilesBytes: Int) {
        self.maxFilesBytes = maxFilesBytes
    }
}

/// Someone a mail may be written to, for suggestions as the person types.
public struct Person: Codable, Hashable, Sendable, Identifiable {
    public var email: String
    public var name: String?
    /// Their newest mail with these inboxes, either way.
    public var lastAt: Date

    public var id: String { email }
    public var address: Address { Address(name: name, email: email) }

    public init(email: String, name: String? = nil, lastAt: Date) {
        self.email = email
        self.name = name
        self.lastAt = lastAt
    }

    /// Whether they are who `text` begins to say, as the server finds people: each of its words starts a word of their
    /// name or their address, whatever its case and accents. One with an @ is an address, and theirs begins so.
    func begins(with text: String) -> Bool {
        if text.contains("@") { return email.lowercased().hasPrefix(text.lowercased()) }
        func words(_ text: String) -> [Substring] {
            text.folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: nil)
                .split { !$0.isLetter && !$0.isNumber }
        }
        let (typed, own) = (words(text), words("\(name ?? "") \(email)"))
        return !typed.isEmpty && typed.allSatisfy { word in own.contains { $0.hasPrefix(word) } }
    }
}

extension Inbox {
    /// Where this inbox may send from, its own address first. A server that doesn't say has its own alone.
    public var sendAddresses: [SendAddress] {
        if let sending, !sending.addresses.isEmpty { return sending.addresses }
        return [SendAddress(email: address.lowercased(), name: name)]
    }

    /// The address a reply to `message` goes out from: the one it came to (its To, then its Cc), else the inbox's own;
    /// the same address again when it answers the inbox's own mail.
    public func replyAddress(to message: Message) -> SendAddress {
        let own = sendAddresses
        func found(_ email: String) -> SendAddress? { own.first { $0.email == email.lowercased() } }
        if message.outgoing, let again = found(message.from.email) { return again }
        return (message.to + message.cc).lazy.compactMap { found($0.email) }.first ?? own[0]
    }
}
