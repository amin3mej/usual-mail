import SwiftUI
import UsualMailKit

/// The composer's top: the company the mail goes out from, its icon, name and address on a band in its colour. It is
/// the first thing seen, so nobody answers as the wrong company. A reply is locked to the address the mail came to; a
/// new mail's is a menu of every inbox and address. On the iPhone it also holds the way out and Send, as a sheet does.
/// In a reply session it holds the way through it (`SessionControls`), on the iPhone in a row of its own.
struct ComposeBand: View {
    let model: ComposeModel
    var session: ReplySession? = nil
    let close: () -> Void
    let send: () -> Void

    #if os(iOS)
        static let height: CGFloat = 60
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
        .background { InboxTint.band(model.inbox).ignoresSafeArea(edges: [.top, .horizontal]) }
        .animation(Motion.reveal, value: model.inboxId)
    }

    private var line: some View {
        HStack(spacing: 12) {
            #if os(iOS)
                Button(action: close) {
                    Icon.close.view(size: 18)
                        .frame(width: 36, height: 36)
                        .background(.white.opacity(0.7), in: Circle())
                        .contentShape(Circle().inset(by: -4))
                }
                .buttonStyle(PlainControlStyle())
                .accessibilityLabel("Close")
                .accessibilityHint("What you have written is kept as a draft.")
                sender.frame(maxWidth: .infinity)
                SendButton(model: model, send: send)
            #else
                sender
                Spacer(minLength: 0)
                if let session { SessionControls(session: session) }
            #endif
        }
        #if os(iOS)
            .padding(.horizontal, 16)
        #else
            .padding(.leading, Self.windowButtons)
            .padding(.trailing, 16)
        #endif
        .frame(height: Self.height)
        .frame(maxWidth: .infinity, alignment: .leading)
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
                .font(Theme.sans(ComposeType.body, weight: .medium))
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
                        .font(Theme.sans(ComposeType.body, weight: .semibold))
                        .foregroundStyle(Theme.ink)
                        .lineLimit(1)
                    mark?.view(size: 13, tint: Theme.secondary)
                }
                Text(verbatim: from.email)
                    .font(Theme.sans(ComposeType.note))
                    .foregroundStyle(Theme.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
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
            VStack(alignment: .leading, spacing: 4) {
                Text(verbatim: "Who is this from?")
                    .font(Theme.sans(16, weight: .medium))
                    .foregroundStyle(Theme.ink)
                    .padding(.bottom, 8)
                    .accessibilityAddTraits(.isHeader)
                ForEach(model.inboxChoices) { inbox in
                    Button {
                        model.choose(inbox)
                        chosen()
                    } label: {
                        SenderRow(inbox: inbox)
                    }
                    .buttonStyle(PlainControlStyle())
                    .disabled(inbox.isPaused)
                }
            }
            .padding(24)
            .frame(maxWidth: 480, alignment: .leading)
            .frame(maxWidth: .infinity)
        }
        .scrollBounceBehavior(.basedOnSize)
    }
}

private struct SenderRow: View {
    let inbox: Inbox
    @Environment(\.isControlHovered) private var hovered

    var body: some View {
        HStack(spacing: 12) {
            Icon(inbox.icon).view(size: 20, tint: InboxTint.ink(inbox))
                .frame(width: 36, height: 36)
                .background(InboxTint.band(inbox), in: Circle())
            VStack(alignment: .leading, spacing: 2) {
                Text(verbatim: inbox.name)
                    .font(Theme.sans(ComposeType.body, weight: .medium))
                    .foregroundStyle(Theme.ink)
                Text(verbatim: inbox.isPaused ? "Paused, so it can't send" : inbox.address)
                    .font(Theme.sans(ComposeType.note))
                    .foregroundStyle(Theme.secondary)
            }
            .lineLimit(1)
            Spacer(minLength: 0)
        }
        .padding(8)
        .background(Color.black.opacity(hovered ? 0.04 : 0), in: RoundedRectangle(cornerRadius: 12))
        .opacity(inbox.isPaused ? 0.5 : 1)
        .contentShape(Rectangle())
        // Its icon level with the question over it.
        .padding(.horizontal, -8)
    }
}
