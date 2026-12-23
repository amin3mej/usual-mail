import CryptoKit
import Foundation

// Mirrors of `core/src/alerts.ts` (docs/contract-alerts.md): the alert itself, which the iPhone's notification extension
// needs too. What a person chooses and how a phone is reached are UsualMailKit's `Models/Alerts.swift`.

/// What an alert is about. One a newer server sends keeps its name; it is shown, without buttons.
public struct AlertKind: RawRepresentable, Codable, Hashable, Sendable {
    public let rawValue: String

    public init(rawValue: String) {
        self.rawValue = rawValue
    }

    /// Mail a person wrote, from a sender who was let in.
    public static let person = AlertKind(rawValue: "person")
    /// A one-time code, or a sign-in link.
    public static let code = AlertKind(rawValue: "code")
    /// Mail from a sender the person chose "always" for.
    public static let sender = AlertKind(rawValue: "sender")
    /// The first mail of someone who isn't let in yet.
    public static let newSender = AlertKind(rawValue: "new_sender")
    /// A thread came back at the time the person chose.
    public static let comeBack = AlertKind(rawValue: "come_back")
    /// A mail the person sent didn't go out.
    public static let sendFailed = AlertKind(rawValue: "send_failed")
}

/// One alert, in the words a device shows, which the server composed.
public struct MailAlert: Codable, Hashable, Sendable, Identifiable {
    public var id: String
    public var kind: AlertKind
    public var inboxId: String
    /// The thread it opens. Nil only when a new mail, which has none, didn't go out.
    public var threadId: String?
    /// The message it is about. Nil for `comeBack` and `sendFailed`.
    public var messageId: String?
    /// `sendFailed` only: the draft.
    public var draftId: String?
    public var title: String
    public var subtitle: String?
    public var body: String
    /// `code` only: the code, to copy. Nil for a sign-in link, which an alert never carries.
    public var code: String?
    public var at: Date

    public init(
        id: String, kind: AlertKind, inboxId: String, threadId: String? = nil, messageId: String? = nil,
        draftId: String? = nil, title: String, subtitle: String? = nil, body: String, code: String? = nil, at: Date
    ) {
        self.id = id
        self.kind = kind
        self.inboxId = inboxId
        self.threadId = threadId
        self.messageId = messageId
        self.draftId = draftId
        self.title = title
        self.subtitle = subtitle
        self.body = body
        self.code = code
        self.at = at
    }

    /// Opens an alert the person's server sealed for this phone ("Reaching an iPhone"): AES-256-GCM, the nonce, the
    /// bytes and the tag together in base64. Throws for another key, or bytes changed on the way.
    public init(opening sealed: String, key: Data) throws {
        guard let bytes = Data(base64Encoded: sealed) else { throw CryptoKitError.incorrectParameterSize }
        let plain = try AES.GCM.open(AES.GCM.SealedBox(combined: bytes), using: SymmetricKey(data: key))
        let decoder = JSONDecoder()
        // The contract's times are in UTC with whole seconds.
        decoder.dateDecodingStrategy = .iso8601
        self = try decoder.decode(MailAlert.self, from: plain)
    }
}
