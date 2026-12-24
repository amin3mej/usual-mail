import AuthenticationServices
import SwiftUI
import UsualMailDesign
import UsualMailKit

/// Signing in with Microsoft, in the first run's connect step, the add sheet and wherever an Outlook inbox is signed in
/// again (`inboxId`): one button opens Microsoft's page in the system's sign-in window, the person picks their account
/// and accepts, and their server finishes the sign-in and keeps the access. The first time, the server has no app
/// registration, so making one shows instead (`MicrosoftRegistrationForm`).
struct MicrosoftSignInStep: View {
    var inboxId: String? = nil
    var title = MicrosoftSignInStep.signIn
    /// Opens Microsoft's page as soon as the server says it can, for a step the person already asked for by a click.
    var startsAtOnce = false
    /// The dark button, for a screen that is there for it; otherwise a light one beside another step's button.
    var prominent = true
    @Environment(MailStore.self) private var store
    @Environment(\.webAuthenticationSession) private var web
    @State private var flow: MicrosoftSignInFlow?
    @State private var running: Task<Void, Never>?

    static let signIn = "Sign in with Microsoft"
    static let words =
        "Sign in with Microsoft and allow Usual Mail to read, sort and send your mail. Your server keeps the access; your "
        + "password stays with Microsoft."
    static let waiting = "Finish on Microsoft's page: choose your account and accept."
    static let anotherRegistration = "Use another app registration…"
    /// After a refusal of the one the person just typed, which may be what is wrong.
    static let changeRegistration = "Change the app registration…"
    static let forAdministrator = "Copy the link for an administrator"
    static let administratorNote =
        "An administrator of your organisation opens it and accepts. Their browser may say it can't open a page at the "
        + "end; it worked all the same."

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if store.isSample {
                StepText(Onboarding.Sample.outlook)
            } else {
                signingIn
            }
        }
        .animation(Motion.reveal, value: flow?.step)
        .task {
            guard flow == nil, !store.isSample else { return }
            let flow = MicrosoftSignInFlow(
                client: store.apiClient, reconnecting: inboxId,
                authenticate: { [web] page, scheme in try await Self.open(page, scheme: scheme, in: web) },
                connected: { [store] in
                    await store.refresh()
                    // The server may have a registration now, so the next mailbox needs none.
                    await store.loadServerInfo()
                })
            self.flow = flow
            await flow.check()
            if startsAtOnce, flow.step == .ready { begin() }
        }
        .onDisappear { running?.cancel() }
    }

    @ViewBuilder private var signingIn: some View {
        switch flow?.step ?? .checking {
        case .checking:
            ProgressView().controlSize(.small)
        case .unavailable(let words):
            StepText(words)
        case .needsRegistration:
            if let flow {
                MicrosoftRegistrationForm(flow: flow, prominent: prominent, signIn: begin)
                    .transition(.blurReveal)
            }
        case .ready:
            button(title)
            QuietButton(Self.anotherRegistration) { flow?.useAnotherRegistration() }
        case .signingIn:
            HStack(spacing: 8) {
                ProgressView().controlSize(.small)
                StepText(Self.waiting)
            }
            QuietButton("Stop waiting", action: stop)
        case .finishing:
            HStack(spacing: 8) {
                ProgressView().controlSize(.small)
                StepText("Connecting your mailbox…")
            }
        case .connected(_, let reconnected):
            StepText(
                reconnected ? "Signed in again. Your mail syncs as before." : "Connected. Your mail is on its way.")
        case .failed(let words, let adminLink):
            StepText(words, color: UsualColor.danger)
            HStack(spacing: 8) {
                button("Try again")
                if let adminLink {
                    CopyButton(text: adminLink.absoluteString, look: .words(Self.forAdministrator))
                }
            }
            if adminLink != nil { StepText(Self.administratorNote, size: 10, color: Theme.time) }
            QuietButton(flow?.bringsRegistration == true ? Self.changeRegistration : Self.anotherRegistration) {
                flow?.useAnotherRegistration()
            }
        }
    }

    private func button(_ title: String) -> some View {
        Button(action: begin) {
            if prominent { DarkButtonLabel(title: title) } else { LightButtonLabel(title: title) }
        }
        .buttonStyle(PlainControlStyle())
        .transition(.blurReveal)
    }

    private func begin() {
        running?.cancel()
        running = Task { await flow?.start() }
    }

    private func stop() {
        running?.cancel()
        flow?.reset()
    }

    /// Shows `page` in the system's sign-in window until it ends at an address with `scheme`, which only this app is
    /// given. Closing the window is the person's choice, not a failure.
    private static func open(_ page: URL, scheme: String, in web: WebAuthenticationSession) async throws -> URL {
        do {
            return try await web.authenticate(using: page, callback: .customScheme(scheme), additionalHeaderFields: [:])
        } catch let error as ASWebAuthenticationSessionError where error.code == .canceledLogin {
            throw CancellationError()
        }
    }
}

/// Making an app registration at Microsoft, which gives mail only to apps registered with it: three steps, with the
/// field for its ID in the second and the redirect address to copy in the third, then the sign-in. The server keeps the
/// registration once a mailbox is connected with it, so this shows once.
struct MicrosoftRegistrationForm: View {
    @Bindable var flow: MicrosoftSignInFlow
    var prominent = true
    let signIn: () -> Void
    @Environment(\.windowSize) private var window
    @State private var showsOrganisation = false
    @FocusState private var typesId: Bool

    static let lead =
        "Microsoft gives mail only to apps registered with it. Registering yours is free and takes a few minutes, and your "
        + "server remembers it for every mailbox after this one."
    static let entra = URL(string: "https://entra.microsoft.com")!
    static let console = "Microsoft Entra"
    static let register = "Register an app"
    static let registerWords =
        "At Microsoft Entra, open App registrations and choose New registration. Name it Usual Mail, and under Supported "
        + "account types choose “Any Entra ID Tenant + Personal Microsoft accounts”."
    static let id = "Paste its ID"
    static let idWords = "It is called Application (client) ID, on the registration's Overview page."
    static let redirect = "Add the way back"
    static let redirectWords =
        "On its Authentication page, add a redirect address for Mobile and desktop applications, and paste this one."
    static let redirectLabel = "Redirect address"
    static let redirectWaits = "On its Authentication page. The address to add shows here once the ID is in."
    static let organisation = "Only for one organisation?"
    static let organisationWords =
        "If your registration takes only your own organisation's accounts, its Directory (tenant) ID goes here too."

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            ScrollViewReader { page in
                FittedScroll(cap: GoogleClientGuide.cap(window: window), floor: 120) { steps }
                    .onChange(of: flow.registration != nil) { _, complete in
                        guard complete else { return }
                        // The last step has its address now, and the iPhone's keyboard would cover it.
                        #if os(iOS)
                            typesId = false
                        #endif
                        withAnimation(Motion.move) { page.scrollTo(Self.redirect, anchor: .bottom) }
                    }
            }
            Button(action: start) {
                if prominent {
                    DarkButtonLabel(title: MicrosoftSignInStep.signIn, enabled: flow.registration != nil)
                } else {
                    LightButtonLabel(title: MicrosoftSignInStep.signIn)
                        .opacity(flow.registration != nil ? 1 : 0.5)
                }
            }
            .buttonStyle(PlainControlStyle())
            .disabled(flow.registration == nil)
            .layoutMark(.connectButton)
        }
        .onAppear { showsOrganisation = !flow.tenant.isEmpty }
    }

    private var steps: some View {
        VStack(alignment: .leading, spacing: 16) {
            StepText(Self.lead, color: Theme.ink)
            NumberedStep(number: 1, title: Self.register, page: Self.entra, place: Self.console) {
                StepText(Self.registerWords)
            }
            NumberedStep(number: 2, title: Self.id) {
                StepText(Self.idWords)
                StepInput(
                    label: "Application (client) ID", prompt: "00000000-0000-0000-0000-000000000000",
                    text: $flow.clientId
                )
                .focused($typesId)
                .onSubmit(start)
            }
            NumberedStep(number: 3, title: Self.redirect) {
                if let registration = flow.registration {
                    StepText(Self.redirectWords)
                    CopyValueRow(label: Self.redirectLabel, value: registration.redirectUri)
                        .transition(.blurReveal)
                } else {
                    StepText(Self.redirectWaits)
                }
            }
            .id(Self.redirect)
            DisclosureRow(title: Self.organisation, isOpen: $showsOrganisation) {
                StepText(Self.organisationWords)
                StepInput(label: "Directory (tenant) ID", text: $flow.tenant)
                    .onSubmit(start)
            }
            if let guide = Onboarding.microsoftSetupGuide {
                WebLink(title: "Open the setup guide", destination: guide)
            }
        }
        .animation(Motion.reveal, value: flow.registration != nil)
    }

    private func start() {
        if flow.registration != nil { signIn() }
    }
}

/// Signing an inbox in again where its account is: with Google or with Microsoft.
struct SignInAgainStep: View {
    let inboxId: String
    let provider: ProviderKind

    /// Whether the apps can sign this inbox in: any Gmail inbox (one connected by hand moves to the server's Google
    /// client) and any Outlook inbox. An IMAP inbox takes new details on the dashboard.
    nonisolated static func signsIn(_ inbox: Inbox) -> Bool {
        inbox.provider == .gmail || inbox.provider == .outlook
    }

    /// Whose page the person signs in on.
    nonisolated static func company(_ provider: ProviderKind?) -> String {
        provider == .outlook ? "Microsoft" : "Google"
    }

    nonisolated static func title(_ provider: ProviderKind) -> String { "Sign in with \(company(provider)) again" }

    var body: some View {
        if provider == .outlook {
            MicrosoftSignInStep(inboxId: inboxId, title: Self.title(provider), startsAtOnce: true)
        } else {
            GoogleSignInStep(inboxId: inboxId, title: Self.title(provider), startsAtOnce: true)
        }
    }
}
