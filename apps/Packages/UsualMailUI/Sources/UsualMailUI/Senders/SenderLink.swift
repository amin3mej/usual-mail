import SwiftUI
import UsualMailKit

/// A mail's sender, whose page shows everything they sent (`SenderPageView`).
struct SenderLink: Hashable {
    let key: SenderKey
    /// As the mail names them, else their address.
    let name: String

    init(key: SenderKey, name: String) {
        self.key = key
        self.name = name
    }

    /// Nil for a thread of only the mailbox's own mail.
    init?(_ thread: MailThread) {
        guard let key = thread.senderKey else { return nil }
        self.key = key
        name = thread.participants.first { $0.email.lowercased() == key.address }?.displayName ?? key.address
    }

    /// In a mail's menus and its details.
    var title: String { "All mail from \(ActionWords.cut(HomeWords.oneLine(name), at: 28))" }
}

/// Opens a sender's page over what the person is looking at.
struct OpenSenderAction {
    let open: @MainActor (SenderLink) -> Void

    @MainActor
    func callAsFunction(_ sender: SenderLink) { open(sender) }
}

extension EnvironmentValues {
    /// Nil on a server older than senders' pages, where no way to one shows.
    @Entry var openSender: OpenSenderAction? = nil
}

/// A window whose mails open their senders' pages.
struct SendersInWindow: ViewModifier {
    @Binding var nav: Navigation
    @Environment(MailStore.self) private var store

    func body(content: Content) -> some View {
        content.environment(\.openSender, store.hasSenderMail ? OpenSenderAction(open: open) : nil)
    }

    private func open(_ sender: SenderLink) {
        withAnimation(Motion.move) { nav.openSender(sender.key, name: sender.name) }
    }
}

/// The sender's page on show, kept while a mail is read from it, so coming back finds it loaded and where it was.
@MainActor
final class KeptSenderPage {
    private var page: SenderPage?

    func page(for sender: SenderKey, in store: MailStore) -> SenderPage {
        if let page, page.key == sender { return page }
        let page = store.senderPage(sender)
        self.page = page
        return page
    }

    /// The window went elsewhere than `sender`.
    func forget(except sender: SenderKey?) {
        if page?.key != sender { page = nil }
    }
}
