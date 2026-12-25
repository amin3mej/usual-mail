import SwiftUI
import UsualMailKit

#if os(macOS)
    /// The switch's plus: adds another mailbox with the same steps as Settings' "Add a mailbox…" and the first run's
    /// connect step (`AddMailboxSheet`: Gmail by `GoogleSignInStep`, which runs `GoogleSignInFlow` with this Mac's own
    /// token and refreshes the store once an inbox connects, and, where the server takes it, IMAP by `ImapForm`), so the
    /// new inbox joins the switch without a relaunch. The chosen profile stays as it was, as after Settings'.
    ///
    /// In a sheet, not a popover: the step follows the sign-in only while it is on screen (it stops when it disappears),
    /// and a popover on the Mac closes as soon as the person goes to another app, here the browser that Google's page
    /// brings forward, so the step would be gone before it could say how the sign-in ended. A sheet stays on the window
    /// while the person is at Google.
    struct AddMailboxButton: View {
        @Environment(MailStore.self) private var store
        @Environment(\.railLook) private var look
        @Environment(\.windowSize) private var window
        @State private var isOpen = false

        /// Its name, beside it while the rail is open, and under the pointer while it is narrow: the sheet's title for
        /// what the server connects.
        static func help(_ info: ServerInfo?) -> String { AddMailboxSheet.title(info) }

        /// What the plus says under the pointer: nothing while its sheet is open, as an open menu's button says nothing,
        /// nor while the rail is open and names it.
        static func tooltip(_ help: String, isOpen: Bool, railOpen: Bool = false) -> String? {
            isOpen || railOpen ? nil : help
        }

        var body: some View {
            let help = Self.help(store.serverInfo)
            Button {
                isOpen = true
            } label: {
                ProfileIcon(icon: .add, selected: false, name: help)
            }
            .buttonStyle(PlainControlStyle())
            .tooltip(Self.tooltip(help, isOpen: isOpen, railOpen: look.isOpen), edge: .trailing)
            .accessibilityLabel(help)
            .sheet(isPresented: $isOpen) {
                AddMailboxSheet { isOpen = false }
                    .environment(store)
                    .environment(\.windowSize, window)
                    .presentedTextSize()
            }
        }
    }
#endif

/// The plus's sheet, and Settings': its title, then the steps for what the server connects (`MailboxChoice`). Where it
/// connects Gmail alone, as before: the shared step, which opens Google's page at once, and the note that another
/// address must be a test user. Where it takes others too: each kind as a choice row, Gmail's and Outlook's step waiting
/// for its button, the other the IMAP form. Then Done, which closes the sheet whenever the person likes:
/// that stops waiting (a sign-in finished at Google afterwards still connects on the server, and its inbox still comes
/// to the switch by the server's `inbox.changed`). Until the store knows what the server connects it asks, so Google's
/// page doesn't open on its own for a person who came to add another mailbox.
struct AddMailboxSheet: View {
    let done: () -> Void
    /// The window the sheet is on, so it never grows taller than it (the presenter passes it on).
    @Environment(\.windowSize) private var window
    @Environment(MailStore.self) private var store
    @State private var asked = false
    @State private var kind = MailboxKind.gmail
    @State private var imap: ImapConnect?

    static let gmailTitle = "Add a Gmail account"
    static let mailboxTitle = "Add a mailbox"

    /// "Add a mailbox" where the server takes another mailbox than Gmail; "Add a Gmail account" otherwise.
    static func title(_ info: ServerInfo?) -> String {
        MailboxChoice.offered(info).count > 1 ? mailboxTitle : gmailTitle
    }

    /// How tall the sheet is on the iPhone: half the screen first for Gmail alone, as the switcher's sheet was, and all
    /// of it where another mailbox is offered, since the choice and its form don't fit in half.
    static func detents(_ info: ServerInfo?) -> Set<PresentationDetent> {
        MailboxChoice.offered(info).count > 1 ? [.large] : [.medium, .large]
    }

    /// The most a sheet takes of its window's height: all of it but a margin, so a long set-up scrolls inside rather
    /// than running past the window. No limit while the window is unknown.
    static func maxHeight(window: CGSize) -> CGFloat? {
        window.height > 0 ? window.height - 48 : nil
    }

    /// The step for a new Gmail inbox: at once where Gmail is all the sheet offers, since the person already asked by
    /// clicking, as with Settings' "Add a Gmail account…"; on its button where another mailbox is offered too. No name,
    /// colour or icon is sent, so the server picks them; the switch draws its icon (`Icon(inbox.icon)`).
    static func step(alone: Bool) -> GoogleSignInStep {
        GoogleSignInStep(startsAtOnce: alone)
    }

    var body: some View {
        let kinds = MailboxChoice.offered(store.serverInfo)
        let shown = kinds.contains(kind) ? kind : .gmail
        VStack(alignment: .leading, spacing: 16) {
            StepTitle(Self.title(store.serverInfo))
            if !ready {
                ProgressView().controlSize(.small)
            } else {
                if kinds.count > 1 {
                    MailboxKindChoice(kinds: kinds, chosen: shown) { kind = $0 }
                }
                switch shown {
                case .gmail:
                    Self.step(alone: kinds.count == 1)
                    // The sample has no Google client to list test users in.
                    if !store.isSample {
                        StepText(GmailStep.testUser, size: 10, color: Theme.time)
                    }
                case .outlook:
                    StepText(MicrosoftSignInStep.words)
                    MicrosoftSignInStep()
                case .imap:
                    StepText(ImapForm.lead)
                    if let imap { ImapForm(model: imap) }
                }
            }
            HStack {
                Spacer(minLength: 0)
                Button(action: done) {
                    LightButtonLabel(title: "Done")
                }
                .buttonStyle(PlainControlStyle())
                // Return is the IMAP form's while it shows.
                .keyboardShortcut(shown == .imap ? nil : .defaultAction)
            }
        }
        .animation(Motion.move, value: shown)
        .scrollsWhenLarge()
        .padding(24)
        #if os(macOS)
            .sheetWidth(380)
        #else
            .frame(maxWidth: .infinity, alignment: .leading)
        #endif
        // At the top of a sheet with room to spare, so the title and the choice stay where they are as the kind changes.
        .frame(maxHeight: Self.maxHeight(window: window), alignment: .top)
        .task {
            if imap == nil { imap = ImapConnect(store: store) }
            if store.serverInfo == nil { await store.loadServerInfo() }
            asked = true
        }
    }

    /// Whether the store knows what the server connects, or has asked: then the steps show.
    private var ready: Bool { asked || store.serverInfo != nil || store.isSample }
}
