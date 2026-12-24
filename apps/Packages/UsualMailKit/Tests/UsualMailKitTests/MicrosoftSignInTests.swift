import Foundation
import Testing

@testable import UsualMailKit

/// Connecting Outlook by signing in with Microsoft (core/src/microsoft.ts): the routes, the models, and the flow the
/// app runs.
struct MicrosoftSignInModelTests {
    private static let clientId = "00000000-aaaa-bbbb-cccc-111111111111"

    @Test func theRoutesSendWhatTheContractSays() async throws {
        let transport = StubTransport { request in
            if request.url!.path == "/v1/microsoft/sign-ins" {
                return .raw(
                    #"{"id":"msi_1","url":"https://login.microsoftonline.com/common/oauth2/v2.0/authorize?x=1","#
                        + #""redirectUri":"msal\#(Self.clientId)://auth","expiresAt":"2026-12-24T10:10:00Z"}"#)
            }
            return .raw(
                #"{"state":"failed","failure":"needs_admin","message":"Ask an administrator.","#
                    + #""adminUrl":"https://login.microsoftonline.com/organizations/v2.0/adminconsent?x=1","later":1}"#)
        }
        let client = APIClient(server: testServer, token: "tok_1", transport: transport)
        let started = try await client.startMicrosoftSignIn(
            MicrosoftSignInInput(name: "Work", icon: .briefcase, client: MicrosoftClient(clientId: Self.clientId)))
        #expect(started.id == "msi_1" && started.redirectUri == "msal\(Self.clientId)://auth")
        var request = try #require(transport.lastRequest)
        #expect(request.httpMethod == "POST" && request.pathAndQuery == "/v1/microsoft/sign-ins")
        #expect(
            request.jsonBody
                == json(#"{"name":"Work","icon":"briefcase","client":{"clientId":"\#(Self.clientId)"}}"#))

        let ended = try await client.finishMicrosoftSignIn(
            id: "msi/1", callback: "msal\(Self.clientId)://auth?error=access_denied")
        #expect(ended.state == .failed && ended.message == "Ask an administrator.")
        #expect(ended.adminUrl?.hasPrefix("https://login.microsoftonline.com/organizations/") == true)
        request = try #require(transport.lastRequest)
        #expect(request.httpMethod == "POST" && request.pathAndQuery == "/v1/microsoft/sign-ins/msi%2F1/finish")
        #expect(request.jsonBody == json(#"{"callback":"msal\#(Self.clientId)://auth?error=access_denied"}"#))
    }

    @Test func theServerSaysWhetherItCan() throws {
        let decoder = MailJSON.decoder()
        let current = try decoder.decode(
            ServerInfo.self,
            from: Data(
                #"{"name":"usual-mail","version":"0.4.0","apiVersion":1,"providers":["gmail","imap","outlook"],"microsoftSignIn":{"available":false}}"#
                    .utf8))
        #expect(current.microsoftSignIn == MicrosoftSignInInfo(available: false) && current.connects(.outlook))
        let older = try decoder.decode(
            ServerInfo.self, from: Data(#"{"name":"usual-mail","version":"0.3.0","apiVersion":1}"#.utf8))
        #expect(older.microsoftSignIn == nil)
    }

    @Test func anOutlookInboxSaysWhichRegistrationItUses() throws {
        let decoder = MailJSON.decoder()
        let words = #"{"kind":"outlook","clientId":"c","tenant":"common","signIn":"microsoft"}"#
        let signedIn = try decoder.decode(InboxConnection.self, from: Data(words.utf8))
        #expect(signedIn == .outlook(clientId: "c", tenant: "common", signIn: "microsoft"))
        #expect(try encodedJSON(signedIn) == json(words))
        #expect(!signedIn.signsInWithGoogle)
    }

    @Test func aRegistrationIsReadAsPeoplePasteIt() {
        let spaced = MicrosoftClient(typed: "  \(Self.clientId.uppercased())\n", tenant: " contoso.example ")
        #expect(spaced == MicrosoftClient(clientId: Self.clientId, tenant: "contoso.example"))
        #expect(spaced?.redirectUri == "msal\(Self.clientId)://auth")
        #expect(MicrosoftClient(typed: Self.clientId, tenant: "  ")?.tenant == nil)
        for notOne in ["", "abc", "00000000-aaaa-bbbb-cccc", "https://entra.microsoft.com"] {
            #expect(MicrosoftClient(typed: notOne) == nil)
        }
    }
}

@MainActor
struct MicrosoftSignInFlowTests {
    private nonisolated static let clientId = "00000000-aaaa-bbbb-cccc-111111111111"
    private nonisolated static let callback = "msal\(clientId)://auth?code=c&state=s"

    /// A server that starts `msi_1` and answers its finish with `ended`.
    private func server(
        info: String = #""microsoftSignIn":{"available":true}"#,
        page: String = "https://login.microsoftonline.com/common/oauth2/v2.0/authorize?state=s",
        ended: String = #"{"state":"connected","inboxId":"inb_9","message":"Connected."}"#
    ) -> StubTransport {
        StubTransport { request in
            switch request.url!.path {
            case "/v1/info": .raw(#"{"name":"usual-mail","version":"0.4.0","apiVersion":1,\#(info)}"#)
            case "/v1/microsoft/sign-ins":
                .raw(
                    #"{"id":"msi_1","url":"\#(page)","redirectUri":"msal\#(Self.clientId)://auth","#
                        + #""expiresAt":"2026-12-24T10:10:00Z"}"#)
            default: .raw(ended)
            }
        }
    }

    /// What the system's sign-in window was asked to show, and how often an inbox was fetched after it.
    @MainActor
    private final class Window {
        var pages: [URL] = []
        var schemes: [String] = []
        var fetched = 0
        var answer: Result<URL, any Error> = .success(URL(string: callback)!)
    }

    private func flow(_ transport: StubTransport, reconnecting: String? = nil, window: Window) -> MicrosoftSignInFlow {
        MicrosoftSignInFlow(
            client: APIClient(server: testServer, token: "tok_1", transport: transport), reconnecting: reconnecting,
            authenticate: { page, scheme in
                window.pages.append(page)
                window.schemes.append(scheme)
                return try window.answer.get()
            }, connected: { window.fetched += 1 })
    }

    @Test func signingInConnectsANewInbox() async throws {
        let transport = server()
        let window = Window()
        let flow = flow(transport, window: window)
        #expect(flow.step == .checking)
        await flow.check()
        #expect(flow.step == .ready)
        await flow.start(name: "Work")
        #expect(flow.step == .connected(inboxId: "inb_9", reconnected: false))
        #expect(window.pages.map(\.host) == ["login.microsoftonline.com"])
        #expect(window.schemes == ["msal\(Self.clientId)"] && window.fetched == 1)
        #expect(
            transport.requests.map(\.pathAndQuery)
                == ["/v1/info", "/v1/microsoft/sign-ins", "/v1/microsoft/sign-ins/msi_1/finish"])
        // The server's own registration: none is sent. And the whole address it ended at goes to the server.
        #expect(transport.requests[1].jsonBody == json(#"{"name":"Work"}"#))
        #expect(transport.requests[2].jsonBody == json(#"{"callback":"\#(Self.callback)"}"#))
    }

    @Test func theFirstSignInBringsARegistration() async throws {
        let transport = server(info: #""microsoftSignIn":{"available":false}"#)
        let window = Window()
        let flow = flow(transport, window: window)
        await flow.check()
        #expect(flow.step == .needsRegistration)
        // Nothing is asked for until the ID is one.
        flow.clientId = "not an id"
        await flow.start()
        #expect(flow.step == .needsRegistration && transport.requests.count == 1 && window.pages.isEmpty)
        flow.clientId = Self.clientId.uppercased()
        flow.tenant = "contoso.example"
        await flow.start()
        #expect(flow.step == .connected(inboxId: "inb_9", reconnected: false))
        #expect(
            transport.requests[1].jsonBody
                == json(#"{"client":{"clientId":"\#(Self.clientId)","tenant":"contoso.example"}}"#))
    }

    @Test func tryingAgainKeepsTheRegistrationThePersonBrought() async throws {
        let transport = server(
            info: #""microsoftSignIn":{"available":false}"#,
            ended: #"{"state":"failed","failure":"declined","message":"It wasn't allowed."}"#)
        let window = Window()
        let flow = flow(transport, window: window)
        await flow.check()
        flow.clientId = Self.clientId
        await flow.start()
        #expect(flow.step == .failed("It wasn't allowed.", adminLink: nil) && flow.bringsRegistration)
        // Straight to Microsoft's page, not back to the form.
        await flow.start()
        #expect(window.pages.count == 2)
        let asked = transport.requests.filter { $0.pathAndQuery == "/v1/microsoft/sign-ins" }
        let same = json(#"{"client":{"clientId":"\#(Self.clientId)"}}"#)
        #expect(asked.map(\.jsonBody) == [same, same])
    }

    @Test func reconnectingUsesTheInboxsOwnRegistration() async throws {
        // Even where the server has none of its own.
        let transport = server(
            info: #""microsoftSignIn":{"available":false}"#,
            ended: #"{"state":"connected","inboxId":"inb_1","reconnected":true,"message":"Connected."}"#)
        let window = Window()
        let flow = flow(transport, reconnecting: "inb_1", window: window)
        await flow.check()
        #expect(flow.step == .ready)
        await flow.start(name: "ignored")
        #expect(flow.step == .connected(inboxId: "inb_1", reconnected: true))
        #expect(transport.requests[1].jsonBody == json(#"{"inboxId":"inb_1"}"#))
    }

    @Test func aFailureShowsTheServersWordsAndTheAdministratorsLink() async throws {
        let window = Window()
        let flow = flow(
            server(
                ended: #"{"state":"failed","failure":"needs_admin","message":"Ask an administrator.","#
                    + #""adminUrl":"https://login.microsoftonline.com/organizations/v2.0/adminconsent"}"#),
            window: window)
        await flow.check()
        await flow.start()
        #expect(
            flow.step
                == .failed(
                    "Ask an administrator.",
                    adminLink: URL(string: "https://login.microsoftonline.com/organizations/v2.0/adminconsent")))
        #expect(window.fetched == 0)
        flow.reset()
        #expect(flow.step == .ready)
        // Another registration instead of the server's.
        flow.useAnotherRegistration()
        #expect(flow.step == .needsRegistration)
        flow.clientId = Self.clientId
        flow.reset()
        #expect(flow.step == .needsRegistration && flow.registration?.clientId == Self.clientId)
    }

    @Test func closingThePageLeadsBackQuietly() async throws {
        let transport = server()
        let window = Window()
        window.answer = .failure(CancellationError())
        let flow = flow(transport, window: window)
        await flow.check()
        await flow.start()
        #expect(flow.step == .ready && window.pages.count == 1)
        #expect(transport.requests.count == 2, "nothing to finish")
    }

    @Test func aPageThatDoesntOpenSaysWhy() async throws {
        let window = Window()
        window.answer = .failure(URLError(.notConnectedToInternet))
        let flow = flow(server(), window: window)
        await flow.check()
        await flow.start()
        guard case .failed(let words, let link) = flow.step else {
            Issue.record("Expected failed")
            return
        }
        #expect(words.hasPrefix("The sign-in couldn't be finished.") && link == nil)
    }

    @Test func onlyAWebPageIsOpened() async throws {
        let window = Window()
        let flow = flow(server(page: "file:///etc/hosts"), window: window)
        await flow.check()
        await flow.start()
        #expect(window.pages.isEmpty)
        guard case .failed = flow.step else {
            Issue.record("Expected failed")
            return
        }
    }

    @Test func anOlderServerSaysSo() async throws {
        let flow = flow(server(info: #""later":1"#), window: Window())
        await flow.check()
        guard case .unavailable(let words) = flow.step else {
            Issue.record("Expected unavailable")
            return
        }
        #expect(words.contains("older"))
    }
}
