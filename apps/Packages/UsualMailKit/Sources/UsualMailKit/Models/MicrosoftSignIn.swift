import Foundation

// Mirrors of `core/src/microsoft.ts`: connecting Outlook by signing in with Microsoft. The app opens Microsoft's page
// and catches the address it ends at; the server holds the sign-in's secrets, finishes it and keeps the token.

/// Whether a server can connect Outlook by signing in with Microsoft. Part of `GET /v1/info`.
public struct MicrosoftSignInInfo: Codable, Hashable, Sendable {
    /// True once the server has an app registration. Until then a sign-in has to bring one.
    public var available: Bool

    public init(available: Bool) {
        self.available = available
    }
}

/// An app registration at Microsoft. It has no secret.
public struct MicrosoftClient: Codable, Hashable, Sendable {
    /// Microsoft's "Application (client) ID".
    public var clientId: String
    /// Whose accounts sign in: nil for any, `organizations`, `consumers`, or one organisation's tenant id or domain.
    public var tenant: String?

    public init(clientId: String, tenant: String? = nil) {
        self.clientId = clientId
        self.tenant = tenant
    }

    /// From what a person typed or pasted: nil until the application ID is one (a UUID). An empty tenant is none.
    public init?(typed clientId: String, tenant: String = "") {
        guard let id = UUID(uuidString: clientId.trimmingCharacters(in: .whitespacesAndNewlines)) else { return nil }
        let tenant = tenant.trimmingCharacters(in: .whitespacesAndNewlines)
        self.init(clientId: id.uuidString.lowercased(), tenant: tenant.isEmpty ? nil : tenant)
    }

    /// Where Microsoft sends the person back, which the registration has to name (`microsoftRedirectUri` in core).
    public var redirectUri: String { "msal\(clientId)://auth" }
}

/// Starting a sign-in (`POST /v1/microsoft/sign-ins`). Person only.
public struct MicrosoftSignInInput: Encodable, Hashable, Sendable {
    /// Reconnect this Outlook inbox in place. Without it, the sign-in connects a new inbox.
    public var inboxId: String?
    /// For a new inbox only. Default: the mailbox's address.
    public var name: String?
    /// For a new inbox only: `#RRGGBB`.
    public var color: String?
    /// For a new inbox only.
    public var icon: InboxIcon?
    /// Sign in with this app registration; the server keeps it once a mailbox is connected.
    public var client: MicrosoftClient?

    public init(
        inboxId: String? = nil, name: String? = nil, color: String? = nil, icon: InboxIcon? = nil,
        client: MicrosoftClient? = nil
    ) {
        self.inboxId = inboxId
        self.name = name
        self.color = color
        self.icon = icon
        self.client = client
    }
}

/// A sign-in that was started: the page to open and the address to catch.
public struct MicrosoftSignInStart: Codable, Hashable, Sendable {
    public var id: String
    public var url: String
    /// What the address the page ends at starts with; its scheme is the app's to catch.
    public var redirectUri: String
    public var expiresAt: Date

    public init(id: String, url: String, redirectUri: String, expiresAt: Date) {
        self.id = id
        self.url = url
        self.redirectUri = redirectUri
        self.expiresAt = expiresAt
    }
}

/// How a sign-in ended (`POST /v1/microsoft/sign-ins/:id/finish`). The server's words are always there, so the app
/// needs none of its own for why it failed.
public struct MicrosoftSignIn: Codable, Hashable, Sendable {
    public enum State: OpenEnum {
        case connected, failed
        case unknown(String)

        public static let known: [State] = [.connected, .failed]

        public var rawValue: String {
            switch self {
            case .connected: "connected"
            case .failed: "failed"
            case .unknown(let raw): raw
            }
        }
    }

    public var state: State
    public var inboxId: String?
    /// True when an inbox that was there was reconnected in place.
    public var reconnected: Bool?
    /// What happened, in words a person can act on.
    public var message: String
    /// Where an administrator of the person's organisation allows the app, when that may be what is missing.
    public var adminUrl: String?

    public init(
        state: State, inboxId: String? = nil, reconnected: Bool? = nil, message: String, adminUrl: String? = nil
    ) {
        self.state = state
        self.inboxId = inboxId
        self.reconnected = reconnected
        self.message = message
        self.adminUrl = adminUrl
    }
}
