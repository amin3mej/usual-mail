import SwiftUI
import UsualMailDesign
import UsualMailKit

/// After Send, at the window's foot over the undo strip: the mail on its way, with Undo for the ten seconds the server
/// holds it, which opens it again to go on writing; then "Sent.", for a moment. One planned for later says when. One
/// that didn't go says why and stays until it is opened or put away, whichever device sent it.
struct SendStrip: View {
    @Environment(MailStore.self) private var store
    @Environment(\.compose) private var compose
    /// Why Undo couldn't: the mail had gone, or the server couldn't be asked.
    @State private var refused: String?
    @State private var undoing = false
    /// The height of one line, whose half the strip's corners are.
    @Grown private var height = UndoStrip.height

    var body: some View {
        Group {
            if let refused {
                strip { words(refused) }
                    .task(id: refused) {
                        guard (try? await Task.sleep(for: .seconds(6))) != nil else { return }
                        self.refused = nil
                    }
            } else if let mail = store.shownOutgoing {
                shown(mail)
                    .task(id: mail) { await wait(for: mail) }
            }
        }
        .animation(Motion.move, value: store.shownOutgoing)
        .animation(Motion.move, value: refused)
        .onChange(of: store.shownOutgoing) { _, mail in
            guard let mail else { return }
            AccessibilityNotification.Announcement(SendStripWords.words(mail, now: store.now)).post()
        }
    }

    private func shown(_ mail: OutgoingMail) -> some View {
        strip {
            HStack(spacing: 12) {
                if case .failed = mail.state { Icon.alert.view(tint: UsualColor.danger) }
                words(SendStripWords.words(mail, now: store.now))
            }
            HStack(spacing: 12) { buttons(mail) }
                .stripButtons()
        }
    }

    @ViewBuilder private func buttons(_ mail: OutgoingMail) -> some View {
        switch mail.state {
        case .held(let until):
            // Undo goes as the hold ends, before the server says it is sending.
            TimelineView(.explicit([until])) { _ in
                if store.now < until { undo(mail) }
            }
        case .planned:
            undo(mail)
        case .failed:
            if compose != nil { button("Open") { open(mail) } }
            button("OK") { store.forgetOutgoing(mail.id) }
        case .sent(let note) where note != nil:
            button("OK") { store.forgetOutgoing(mail.id) }
        case .going, .sent:
            EmptyView()
        }
    }

    private func undo(_ mail: OutgoingMail) -> some View {
        button("Undo") {
            guard !undoing else { return }
            undoing = true
            Task {
                defer { undoing = false }
                if let draft = await store.takeBack(draftID: mail.id) {
                    compose?(store.composeTarget(for: draft))
                } else {
                    refused = store.problem?.message
                }
            }
        }
        .disabled(undoing)
    }

    private func open(_ mail: OutgoingMail) {
        store.forgetOutgoing(mail.id)
        compose?(.draft(mail.id))
    }

    /// How long what is over stays: "Sent." a moment, a note or a planned time long enough to read.
    private func wait(for mail: OutgoingMail) async {
        guard let seconds = SendStripWords.stays(mail.state) else { return }
        guard (try? await Task.sleep(for: .seconds(seconds))) != nil else { return }
        store.forgetOutgoing(mail.id)
    }

    /// The undo strip's glass, taller when its words need another line.
    private func strip(@ViewBuilder _ content: () -> some View) -> some View {
        LineOrStack(spacing: 12) { content() }
            .padding(.leading, 16)
            .padding(.trailing, 6)
            .padding(.vertical, 5)
            .grownFrame(maxWidth: 520, minHeight: UndoStrip.height)
            .fixedSize(horizontal: false, vertical: true)
            .glassEffect(.regular.tint(.white.opacity(0.6)), in: RoundedRectangle(cornerRadius: height / 2))
            .transition(.blurReveal)
    }

    private func words(_ text: String) -> some View {
        Text(verbatim: text)
            .sans(12)
            .foregroundStyle(Theme.ink)
            .lines(4)
            .contentTransition(.opacity)
            .padding(.trailing, 10)
    }

    private func button(_ title: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            StripButtonLabel(title: title)
        }
        .buttonStyle(PlainControlStyle())
        .fixedSize()
    }
}

/// The strip's words for a mail on its way, and how long it stays once there is nothing more to say.
enum SendStripWords {
    static func words(_ mail: OutgoingMail, now: Date) -> String {
        let to = mail.people.isEmpty ? "" : " to \(mail.people)"
        return switch mail.state {
        case .held, .going: "Sending\(to)…"
        case .planned(let date): "Goes out\(to) \(SendWords.day(date, now: now))."
        case .sent(let note): ["Sent\(to).", note].compactMap { $0 }.joined(separator: " ")
        case .failed(let why): why.isEmpty ? "Your mail\(to) didn't go out." : "Your mail\(to) didn't go out. \(why)"
        }
    }

    /// In seconds; nil while it is still going, and for one that failed, which stays until the person has seen it.
    static func stays(_ state: OutgoingMail.State) -> Double? {
        switch state {
        case .sent(let note): note == nil ? 4 : 15
        case .planned: 8
        case .held, .going, .failed: nil
        }
    }
}
