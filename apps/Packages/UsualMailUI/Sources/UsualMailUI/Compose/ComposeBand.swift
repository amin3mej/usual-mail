import SwiftUI
import UsualMailKit

/// The composer's top: the company the mail goes out from, its icon in its colour, its name and address. It is the first
/// thing seen, so nobody answers as the wrong company, and its colour lies over the page's top (`ComposeGround`). A reply
/// is locked to the address the mail came to; a new mail's is a menu of every inbox and address. On the iPhone it stands
/// in the middle of the line, between the way out and Send, which comes once there is something to send from. In a reply
/// session it holds the way through it (`SessionControls`), on the iPhone in a row of its own.
struct ComposeBand: View {
    let model: ComposeModel
    var session: ReplySession? = nil
    let close: () -> Void
    let send: () -> Void

    #if os(iOS)
        /// 16 above and below its buttons, as they are from the sides.
        static let height: CGFloat = 72
    #else
        static let height: CGFloat = 52
        /// Clear of the window's three buttons.
        static let windowButtons: CGFloat = 78
    #endif

    /// Why a reply's address can't be changed.
    static let locked = "Your answer goes out from the address this mail came to."

    var body: some View {
        VStack(spacing: 0) {
            line
            #if os(iOS)
                if let session { SessionControls(session: session).padding(.horizontal, 16).padding(.bottom, 12) }
            #endif
        }
        .barTextSize()
        .animation(Motion.reveal, value: model.inboxId)
    }

    @ViewBuilder private var line: some View {
        #if os(iOS)
            CentredLine {
                Button(action: close) {
                    FootIcon(icon: .close)
                }
                .buttonStyle(PlainControlStyle())
                .accessibilityLabel("Close")
                .accessibilityHint("What you have written is kept as a draft.")
                sender
                ZStack {
                    if model.inbox != nil { SendButton(model: model, send: send).transition(.opacity) }
                }
            }
            .padding(.horizontal, 16)
            .frame(height: Self.height)
        #else
            HStack(spacing: 12) {
                sender
                Spacer(minLength: 0)
                if let session { SessionControls(session: session) }
            }
            .padding(.leading, Self.windowButtons)
            .padding(.trailing, 16)
            .frame(height: Self.height)
            .frame(maxWidth: .infinity, alignment: .leading)
        #endif
    }

    @ViewBuilder private var sender: some View {
        if let inbox = model.inbox, let from = model.sender {
            if model.mayChooseSender, model.phase == .writing {
                Menu {
                    SenderMenu(model: model)
                } label: {
                    SenderLabel(inbox: inbox, from: from, mark: .expand)
                }
                .menuStyle(.button)
                .buttonStyle(PlainControlStyle())
                .menuIndicator(.hidden)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityLabel("From \(inbox.name), \(from.email)")
                .accessibilityHint("Chooses which inbox it goes out from.")
            } else {
                SenderLabel(inbox: inbox, from: from, mark: model.kind == .reply ? .lock : nil)
                    .help(model.kind == .reply ? Self.locked : "")
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel("From \(inbox.name), \(from.email)")
                    .accessibilityHint(model.kind == .reply ? Self.locked : "")
            }
        } else {
            Text(verbatim: "New mail")
                .sans(ComposeType.body, weight: .medium)
                .foregroundStyle(Theme.ink)
        }
    }
}

/// The company a mail goes out from: its icon in its colour, its name, and the address.
private struct SenderLabel: View {
    let inbox: Inbox
    let from: SendAddress
    /// After the name: the lock of a reply, or the arrow of a menu.
    let mark: Icon?

    var body: some View {
        HStack(spacing: 10) {
            Icon(inbox.icon).view(size: 20, tint: InboxTint.ink(inbox))
            VStack(alignment: .leading, spacing: 1) {
                HStack(spacing: 4) {
                    Text(verbatim: inbox.name)
                        .sans(ComposeType.body, weight: .medium)
                        .foregroundStyle(Theme.ink)
                        .lineLimit(1)
                    mark?.view(size: 13, tint: Theme.secondary)
                }
                if from.email != inbox.name {
                    Text(verbatim: from.email)
                        .sans(ComposeType.note)
                        .foregroundStyle(Theme.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
            }
        }
        .contentShape(Rectangle())
    }
}

/// Every address a new mail may go out from: an inbox with one address is a row of its name, one with more a section.
private struct SenderMenu: View {
    let model: ComposeModel

    var body: some View {
        ForEach(model.inboxChoices) { inbox in
            let addresses = inbox.sendAddresses
            Section(inbox.name) {
                ForEach(addresses, id: \.email) { address in
                    Toggle(
                        address.email,
                        isOn: Binding(
                            get: { model.inboxId == inbox.id && model.sender?.email == address.email },
                            set: { _ in model.choose(inbox, address: address) }))
                }
            }
            .disabled(inbox.isPaused)
        }
    }
}

/// A new mail written from "All inboxes" asks which company is writing before anything else, so it never goes out from
/// whichever happened to be first.
struct SenderChoice: View {
    let model: ComposeModel
    let chosen: () -> Void

    var body: some View {
        ScrollView {
            VStack(spacing: 16) {
                SectionTitle(title: "Who is this from?")
                VStack(spacing: 0) {
                    let choices = model.inboxChoices
                    ForEach(choices) { inbox in
                        Button {
                            model.choose(inbox)
                            chosen()
                        } label: {
                            SenderRow(inbox: inbox, ruled: inbox.id != choices.last?.id)
                        }
                        .buttonStyle(PlainControlStyle())
                        .disabled(inbox.isPaused)
                    }
                }
                .clipShape(RoundedRectangle(cornerRadius: 16))
                .paper(in: RoundedRectangle(cornerRadius: 16))
            }
            .padding(.horizontal, ComposeView.inset)
            .padding(.top, 12)
            .padding(.bottom, 24)
            .grownFrame(maxWidth: 480, alignment: .leading)
            .frame(maxWidth: .infinity)
        }
        .scrollBounceBehavior(.basedOnSize)
    }
}

/// An inbox to write from, a row of the white box: its icon, its name, and its address where that isn't its name.
private struct SenderRow: View {
    let inbox: Inbox
    /// A hairline under it, over the next.
    let ruled: Bool
    @Environment(\.isControlHovered) private var hovered

    #if os(iOS)
        private static let height: CGFloat = 56
    #else
        private static let height: CGFloat = 48
    #endif

    var body: some View {
        HStack(spacing: 12) {
            Icon(inbox.icon).view(size: 16, tint: InboxTint.ink(inbox))
                .grownFrame(width: 32, height: 32)
                .background(InboxTint.band(inbox), in: Circle())
            VStack(alignment: .leading, spacing: 2) {
                Text(verbatim: inbox.name)
                    .sans(ComposeType.field, weight: .medium)
                    .foregroundStyle(Theme.ink)
                if let under = Self.under(inbox) {
                    Text(verbatim: under)
                        .sans(ComposeType.note)
                        .foregroundStyle(Theme.secondary)
                }
            }
            .lines(1)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .grownFrame(minHeight: Self.height)
        .opacity(inbox.isPaused ? 0.5 : 1)
        .background(Color.black.opacity(hovered ? 0.035 : 0))
        .overlay(alignment: .bottom) {
            // From where the names begin.
            if ruled { Rectangle().fill(Theme.cardRule).frame(height: 1).padding(.leading, 56) }
        }
        .contentShape(Rectangle())
    }

    private static func under(_ inbox: Inbox) -> String? {
        if inbox.isPaused { return "Paused, so it can't send" }
        return inbox.address == inbox.name ? nil : inbox.address
    }
}
