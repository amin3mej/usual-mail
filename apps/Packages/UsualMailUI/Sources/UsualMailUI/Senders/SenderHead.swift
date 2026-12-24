import SwiftUI
import UsualMailKit

/// The top of a sender's page: who they are, how much they sent, how they stand, and what can be done to all of it
/// (`SenderOffer`), with a rule for what they send next (`RuleSheet`). Throwing it all away and unsubscribing ask
/// first; the undo strip says what was done, whichever.
struct SenderHead: View {
    let page: SenderPage
    let name: String
    @Environment(MailStore.self) private var store
    @Environment(\.openRule) private var openRule

    var body: some View {
        let mail = page.mail
        VStack(alignment: .leading, spacing: 14) {
            who(mail)
            if let mail {
                VStack(alignment: .leading, spacing: 4) {
                    Text(verbatim: SenderWords.count(mail, now: store.now))
                        .foregroundStyle(Theme.body)
                        .contentTransition(.numericText())
                    if let words = SenderWords.standing(mail.standing) {
                        Text(verbatim: words)
                            .foregroundStyle(Theme.secondary)
                            .transition(.blurReveal)
                    }
                    asked(mail)
                }
                .font(Theme.sans(12))
                offers(mail)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .animation(Motion.move, value: mail)
    }

    /// As their newest mail names them, else as the mail the page was opened from does.
    private var shownName: String {
        let own = HomeWords.oneLine(page.mail?.name ?? "")
        return own.isEmpty ? HomeWords.oneLine(name) : own
    }

    private func who(_ mail: SenderMail?) -> some View {
        let address = page.key.address
        let inbox = store.lists.inboxes.count > 1 ? store.lists.inbox(id: page.key.inboxId)?.name : nil
        return HStack(spacing: 12) {
            Avatar(name: shownName, key: address, avatar: mail?.avatar, size: 32)
            VStack(alignment: .leading, spacing: 2) {
                Text(verbatim: shownName)
                    .font(Theme.sans(16, weight: .medium))
                    .foregroundStyle(Theme.ink)
                    .lineLimit(2)
                    .accessibilityAddTraits(.isHeader)
                // The address kept whole, the inbox's name cut when the line is too long.
                HStack(spacing: 0) {
                    if shownName != address {
                        Text(verbatim: address).truncationMode(.middle).layoutPriority(1)
                    }
                    if let inbox { Text(verbatim: shownName == address ? inbox : " · \(inbox)") }
                }
                .lineLimit(1)
                .font(Theme.sans(12))
                .foregroundStyle(Theme.secondary)
            }
            #if os(macOS)
                .textSelection(.enabled)
            #endif
        }
        .contentShape(Rectangle())
        .contextMenu { CopyAddress(email: address) }
    }

    /// How asking them to stop went, and their page to open when that is left to the person.
    @ViewBuilder private func asked(_ mail: SenderMail) -> some View {
        if let words = SenderWords.asked(mail) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(verbatim: words).foregroundStyle(Theme.secondary)
                if mail.unsubscribe?.state == .needsPerson, let page = mail.unsubscribe?.page {
                    SettingsView.link("Open their page", size: 12) { Links.open(page) }
                }
            }
            .transition(.blurReveal)
        }
    }

    private func offers(_ mail: SenderMail) -> some View {
        let sendsLists = page.threads.contains { $0.category == .newsletter || $0.category == .notification }
        return FlowLayout {
            ForEach(SenderOffer.all(for: mail, sendsLists: sendsLists), id: \.self) { offer in
                OfferButton(offer: offer, mail: mail, name: shownName) { act(offer) }
            }
            if mail.standing == .letIn, let alerts = page.threads.first.flatMap({ SenderAlertsChoice($0, in: store) }) {
                Menu {
                    SenderAlertsOptions(choice: alerts)
                } label: {
                    PaperButtonLabel(title: SenderWords.alerts(alerts.chosen), icon: .alerts)
                }
                .menuStyle(.button)
                .buttonStyle(PlainControlStyle())
                .menuIndicator(.hidden)
            }
            if mail.standing == .letIn, let openRule {
                Button {
                    openRule(.new(SenderLink(key: page.key, name: shownName), mail: nil))
                } label: {
                    PaperButtonLabel(title: SenderWords.rule, icon: .rules)
                }
                .buttonStyle(PlainControlStyle())
            }
        }
        .disabled(page.acting != nil)
    }

    private func act(_ offer: SenderOffer) {
        let page = page
        Task {
            switch offer {
            case .letIn: await page.letIn()
            case .archive: await page.act(.done)
            case .read: await page.act(.read)
            case .trash: await page.act(.trash)
            case .block: await page.block()
            case .unsubscribe: await page.unsubscribe()
            }
        }
    }
}

/// One of the offers. What asks first does so from its own button.
private struct OfferButton: View {
    let offer: SenderOffer
    let mail: SenderMail
    let name: String
    let act: () -> Void
    @State private var isAsking = false

    var body: some View {
        let question = offer.question(for: mail, name: name)
        Button {
            if question == nil { act() } else { isAsking = true }
        } label: {
            PaperButtonLabel(title: offer.title(for: mail), icon: offer.icon)
        }
        .buttonStyle(PlainControlStyle())
        .question(question, isPresented: $isAsking, yes: act)
    }
}
