import SwiftUI
import UsualMailKit

/// The kinds of mailbox the first run's connect step and the add sheet connect.
enum MailboxKind: Hashable, Sendable {
    /// By signing in with Google (`GoogleSignInStep`).
    case gmail
    /// By signing in with Microsoft (`MicrosoftSignInStep`).
    case outlook
    /// By IMAP, with SMTP for sending (`ImapForm`).
    case imap

    /// The kind of inbox it connects.
    var provider: ProviderKind {
        switch self {
        case .gmail: .gmail
        case .outlook: .outlook
        case .imap: .imap
        }
    }
}

/// What the connect step and the add sheet offer: Gmail always, as before; Outlook where the server signs in with
/// Microsoft (since 0.4.0); and another mailbox by IMAP where it takes it (`ServerInfo.connects(.imap)`: listed, or a
/// server before 0.2.0, which sends no list and takes both; none on Cloudflare). Until the server has said what it is,
/// Gmail alone, so nothing it can't connect is offered.
enum MailboxChoice {
    static func offered(_ info: ServerInfo?) -> [MailboxKind] {
        guard let info else { return [.gmail] }
        return [.gmail] + (info.microsoftSignIn != nil ? [.outlook] : []) + (info.connects(.imap) ? [.imap] : [])
    }

    /// Each kind's row.
    static func title(_ kind: MailboxKind) -> String {
        switch kind {
        case .gmail: "Gmail"
        case .outlook: "Outlook or Microsoft 365"
        case .imap: "Another mailbox (IMAP)"
        }
    }
}

/// The kinds offered as choice rows, side by side where they fit, one above the other where they don't.
struct MailboxKindChoice: View {
    let kinds: [MailboxKind]
    let chosen: MailboxKind
    let choose: (MailboxKind) -> Void

    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 8) { rows }
            VStack(spacing: 6) { rows }
        }
    }

    private var rows: some View {
        ForEach(kinds, id: \.self) { kind in
            ChoiceRow(title: MailboxChoice.title(kind), selected: kind == chosen) {
                withAnimation(Motion.move) { choose(kind) }
            }
        }
    }
}
