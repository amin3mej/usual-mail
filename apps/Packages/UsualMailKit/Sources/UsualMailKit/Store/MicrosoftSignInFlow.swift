import Foundation

/// Connecting Outlook by signing in with Microsoft, or reconnecting an Outlook inbox in place. Microsoft gives mail
/// only to apps registered with it, so the first time the person brings an app registration's id; the server keeps it
/// once it worked. The app opens Microsoft's page in the system's sign-in window, which hands back the address the page
/// ends at, and the server does the rest.
@MainActor
@Observable
public final class MicrosoftSignInFlow {
    public enum Step: Hashable, Sendable {
        /// Asking the server whether it can.
        case checking
        /// It can't, or it couldn't be asked.
        case unavailable(String)
        /// Making an app registration, and its id.
        case needsRegistration
        /// Microsoft's sign-in is one click away.
        case ready
        /// Microsoft's page is open, or about to be.
        case signingIn
        /// The person is back; the server finishes.
        case finishing
        /// The inbox connected, or reconnected in place.
        case connected(inboxId: String?, reconnected: Bool)
        /// It didn't work, in the server's words, with the page for an administrator when that may be what is missing.
        case failed(String, adminLink: URL?)
    }

    public private(set) var step: Step = .checking
    /// The registration as the person types it (`needsRegistration`).
    public var clientId = ""
    public var tenant = ""
    /// The Outlook inbox being reconnected, or nil to connect a new one.
    public let inboxId: String?

    /// Shows a page and returns the address it ends at once that has the scheme given, or throws: `CancellationError`
    /// when the person closed it.
    public typealias Authenticate = @MainActor (_ page: URL, _ scheme: String) async throws -> URL

    @ObservationIgnored private let client: APIClient
    @ObservationIgnored private let authenticate: Authenticate
    @ObservationIgnored private let connected: @MainActor () async -> Void
    /// Whether the registration in the fields is used, not the server's: the person was asked for one, or chose to.
    @ObservationIgnored public private(set) var bringsRegistration = false

    /// `connected` runs once an inbox connected, to fetch it.
    public init(
        client: APIClient, reconnecting inboxId: String? = nil, authenticate: @escaping Authenticate,
        connected: @escaping @MainActor () async -> Void
    ) {
        self.client = client
        self.inboxId = inboxId
        self.authenticate = authenticate
        self.connected = connected
    }

    /// The registration in the fields, once its id is one.
    public var registration: MicrosoftClient? { MicrosoftClient(typed: clientId, tenant: tenant) }

    /// Asks the server whether it can connect Outlook, and whether it has a registration. An inbox being reconnected
    /// has its own.
    public func check() async {
        step = .checking
        do {
            guard let info = try await client.info().microsoftSignIn else {
                step = .unavailable(
                    "Your server is older than signing in with Microsoft. Once whoever runs it updates it, you can sign "
                        + "in here.")
                return
            }
            bringsRegistration = !info.available && inboxId == nil
            step = bringsRegistration ? .needsRegistration : .ready
        } catch {
            step = .unavailable("Your server couldn't be asked. \(Self.words(error))")
        }
    }

    /// Asks for a registration, though there is one: the person has another to use, or Microsoft refused it.
    public func useAnotherRegistration() {
        bringsRegistration = true
        step = .needsRegistration
    }

    /// Back to where the person starts: the fields as they left them, or the button.
    public func reset() {
        step = bringsRegistration ? .needsRegistration : .ready
    }

    /// Opens Microsoft's sign-in, waits for the person to come back, and has the server finish it. Closing the page
    /// leads back to where they were, with nothing said. `name`, `color` and `icon` are for a new inbox.
    public func start(name: String? = nil, color: String? = nil, icon: InboxIcon? = nil) async {
        let registration = bringsRegistration ? registration : nil
        guard registration != nil || !bringsRegistration else { return }
        step = .signingIn
        do {
            let started = try await client.startMicrosoftSignIn(
                inboxId.map { MicrosoftSignInInput(inboxId: $0, client: registration) }
                    ?? MicrosoftSignInInput(name: name, color: color, icon: icon, client: registration))
            // Only a web page is opened, whatever a server says.
            guard let page = URL(string: started.url),
                GoogleSignInFlow.webSchemes.contains(page.scheme?.lowercased() ?? ""),
                let scheme = URL(string: started.redirectUri)?.scheme
            else {
                step = .failed(
                    "Your server answered with an address that isn't a web page, so nothing was opened.", adminLink: nil
                )
                return
            }
            let callback = try await authenticate(page, scheme)
            step = .finishing
            let ended = try await client.finishMicrosoftSignIn(id: started.id, callback: callback.absoluteString)
            guard ended.state == .connected else {
                step = .failed(ended.message, adminLink: ended.adminUrl.flatMap(URL.init(string:)))
                return
            }
            await connected()
            step = .connected(inboxId: ended.inboxId, reconnected: ended.reconnected ?? (inboxId != nil))
        } catch is CancellationError {
            reset()
        } catch {
            step = .failed("The sign-in couldn't be finished. \(Self.words(error))", adminLink: nil)
        }
    }

    private static func words(_ error: any Error) -> String {
        (error as? APIError)?.errorDescription ?? error.localizedDescription
    }
}
