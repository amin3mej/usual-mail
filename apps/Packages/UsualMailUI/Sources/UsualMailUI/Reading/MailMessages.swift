import SwiftUI
import UsualMailKit

/// The subject with when the last message came, and who wrote it with their address. Once the messages come, the
/// sender line ends in a chevron, and pressing the line opens that message's details just under the bar
/// (`ReadingView`), or over the mail in a reply session (`SessionMail`).
struct MailHeader: View {
    let thread: MailThread
    let latest: Message?
    let inbox: Inbox?
    /// The subject in the person's language, while the mail shows in it.
    var subject: String? = nil
    /// The message whose details show, by id.
    @Binding var detailsOf: String?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        // The latest incoming message's From and picture; until the messages come, the row's own (`shownSender`).
        let shown = HomeWords.shownSender(of: thread, inbox: inbox)
        let sender = latest?.from ?? shown.address
        let picture = if let latest { MailPage.picture(of: latest) } else { shown.avatar }
        VStack(alignment: .leading, spacing: 8) {
            LineOrStack(alignment: .top) {
                Text(verbatim: subject ?? (thread.subject.isEmpty ? "(no subject)" : thread.subject))
                    .sans(16, weight: .medium)
                    .foregroundStyle(Theme.ink)
                    .textSelection(.enabled)
                LineSpacer(minLength: 12)
                TimelineView(.everyMinute) { context in
                    Text(HomeWords.ago(thread.lastMessageAt, now: context.date))
                        .sans(10)
                        .foregroundStyle(Theme.time)
                }
            }
            if let latest, let sender {
                let expanded = detailsOf == latest.id
                Button {
                    withAnimation(DetailsToggle.animation(reduceMotion: reduceMotion)) {
                        detailsOf = expanded ? nil : latest.id
                    }
                } label: {
                    HStack(spacing: 8) {
                        Avatar(name: sender.displayName, key: sender.email, avatar: picture)
                        Text(verbatim: MailPage.senderLine(sender))
                            .sans(12)
                            .foregroundStyle(Theme.secondary)
                        Spacer(minLength: 12)
                        DetailsChevron(expanded: expanded)
                    }
                    .contentShape(Rectangle().inset(by: -8))
                    .touchRoom()
                    .rowHover()
                }
                .buttonStyle(PlainControlStyle())
                .detailsToggle(expanded)
            } else if let sender {
                HStack(spacing: 8) {
                    Avatar(name: sender.displayName, key: sender.email, avatar: picture)
                    Text(verbatim: MailPage.senderLine(sender))
                        .sans(12)
                        .foregroundStyle(Theme.secondary)
                        .textSelection(.enabled)
                }
            }
        }
    }
}

/// The thread's messages, oldest first: earlier ones folded to a line that opens on a click, the newest open. Each
/// open message's line has its own details (`MessageLine`), except the one the header's line already opens. Over an answer
/// (`SessionMail`), where there is less room, the earlier ones are one line at first, and the newest starts with its words.
struct MailMessages: View {
    let messages: [Message]
    let client: APIClient
    /// The thread's inbox, for the details' Inbox line and "you".
    let inbox: Inbox?
    /// The message the header's sender line shows, whose details open there.
    let headerMessageID: String?
    /// Whether the earlier ones are one line at first.
    var brief = false
    /// On the mail page, where a message may show in the person's language, and what that one is.
    var translation: MailTranslation? = nil
    var language = TranslationLanguage.standard
    /// Called with the messages that stand open, at first and whenever they change.
    var opens: ([Message]) -> Void = { _ in }
    @State private var showsEarlier = false
    @State private var unfolded: Set<String> = []
    /// The messages whose details show.
    @State private var detailed: Set<String> = []
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let gathers = brief && messages.count > 1
        VStack(alignment: .leading, spacing: 16) {
            if gathers {
                Button {
                    withAnimation(Motion.move) { showsEarlier.toggle() }
                } label: {
                    EarlierMessages(count: messages.count - 1, open: showsEarlier).rowHover()
                }
                .buttonStyle(PlainControlStyle())
                .accessibilityValue(showsEarlier ? "Expanded" : "Collapsed")
            }
            ForEach(gathers && !showsEarlier ? messages.suffix(1) : messages) { message in
                let newest = message.id == messages.last?.id
                if newest {
                    if messages.count > 1, !gathers || showsEarlier || message.id != headerMessageID {
                        line(message)
                        details(message)
                    }
                    words(of: message)
                } else if unfolded.contains(message.id) {
                    line(message) {
                        withAnimation(Motion.move) {
                            _ = unfolded.remove(message.id)
                            _ = detailed.remove(message.id)
                        }
                    }
                    details(message)
                    words(of: message)
                        .transition(.blurReveal)
                } else {
                    Button {
                        withAnimation(Motion.move) { _ = unfolded.insert(message.id) }
                    } label: {
                        FoldedMessage(message: message).rowHover()
                    }
                    .buttonStyle(PlainControlStyle())
                }
                if !newest { Divider().opacity(0.5) }
            }
        }
        // A newer message folds the newest: its details close with it, and don't open again when it is unfolded.
        .onChange(of: messages.map(\.id)) { _, ids in
            detailed = detailed.filter { $0 == ids.last || unfolded.contains($0) }
        }
        .onChange(of: messages.filter { $0.id == messages.last?.id || unfolded.contains($0.id) }, initial: true) {
            opens($1)
        }
    }

    /// An open message as its sender wrote it, or in the person's language, which one quiet line over it says.
    private func words(of message: Message) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            if let translation, translation.shows(message) {
                Text(verbatim: TranslationWords.shown(in: language))
                    .sans(10)
                    .foregroundStyle(Theme.time)
                    .transition(.blurReveal)
            }
            MessageBody(message: translation?.shown(message) ?? message, client: client)
        }
    }

    /// An open message's line, with its details' chevron unless the header has them; `fold` folds it.
    private func line(_ message: Message, fold: (() -> Void)? = nil) -> MessageLine {
        let own = MailPage.ownDetails(in: messages, header: headerMessageID).contains(message.id)
        return MessageLine(
            message: message, expanded: own ? detailed.contains(message.id) : nil,
            toggle: {
                withAnimation(DetailsToggle.animation(reduceMotion: reduceMotion)) {
                    if detailed.remove(message.id) == nil { detailed.insert(message.id) }
                }
            }, fold: fold)
    }

    @ViewBuilder
    private func details(_ message: Message) -> some View {
        if detailed.contains(message.id) {
            MessageDetails(message: message, inbox: inbox)
                .transition(.blurReveal)
        }
    }
}

/// An open message's line in a thread: who and when, then the chevron for its details when it has its own (`expanded`
/// not nil). Pressing the line folds an earlier message (`fold`), the chevron then opens the details; the newest
/// message's line, which folds nothing, opens them itself, as the header's does.
private struct MessageLine: View {
    let message: Message
    /// Whether its details show; nil when the header's line has them.
    let expanded: Bool?
    let toggle: () -> Void
    var fold: (() -> Void)? = nil

    var body: some View {
        if let fold {
            HStack(spacing: 8) {
                Button(action: fold) {
                    MessageFrom(message: message).rowHover()
                }
                .buttonStyle(PlainControlStyle())
                if let expanded {
                    Button(action: toggle) {
                        DetailsChevron(expanded: expanded)
                            // 44 points to press, the least Apple asks for a touch, the line staying as tall as it was.
                            .contentShape(Rectangle().inset(by: -14))
                    }
                    .buttonStyle(PlainControlStyle())
                    // Named for whose message, so VoiceOver's list of buttons isn't "Details, Details…".
                    .accessibilityLabel(MailPage.detailsLabel(for: message))
                    .detailsToggle(expanded)
                }
            }
        } else if let expanded {
            Button(action: toggle) {
                HStack(spacing: 8) {
                    MessageFrom(message: message)
                    DetailsChevron(expanded: expanded)
                }
                .contentShape(Rectangle().inset(by: -8))
                .touchRoom()
                .rowHover()
            }
            .buttonStyle(PlainControlStyle())
            .detailsToggle(expanded)
        } else {
            MessageFrom(message: message)
        }
    }
}

/// The earlier messages as one line: how many there are.
private struct EarlierMessages: View {
    let count: Int
    let open: Bool

    var body: some View {
        HStack(spacing: 8) {
            Text(verbatim: MailPage.earlier(count))
                .sans(12)
                .foregroundStyle(Theme.secondary)
            Spacer(minLength: 12)
            DetailsChevron(expanded: open)
        }
        .contentShape(Rectangle().inset(by: -8))
    }
}

/// An earlier message, folded: who, the first words, when.
private struct FoldedMessage: View {
    let message: Message

    var body: some View {
        MessageHead(message: message) {
            Text(verbatim: message.outgoing ? "You" : message.from.displayName)
                .sans(12, weight: .medium)
                .foregroundStyle(Theme.ink)
            Text(verbatim: MailPage.firstWords(of: message))
                .sans(12)
                .foregroundStyle(Theme.secondary)
                .lines(1)
        }
    }
}

/// An open earlier message's line: who and when.
private struct MessageFrom: View {
    let message: Message

    var body: some View {
        MessageHead(message: message) {
            Text(verbatim: message.outgoing ? "You" : MailPage.senderLine(message.from))
                .sans(12)
                .foregroundStyle(Theme.secondary)
        }
    }
}

/// A message's line: whom it is from by their avatar, what it says of it, and at the end when.
private struct MessageHead<Words: View>: View {
    let message: Message
    @ViewBuilder let words: Words
    @Environment(\.stacksLines) private var stacks

    var body: some View {
        HStack(alignment: stacks ? .top : .center, spacing: 8) {
            Avatar(name: message.from.displayName, key: message.from.email, avatar: MailPage.picture(of: message))
            LineOrStack(spacing: 8) {
                words
                LineSpacer(minLength: 12)
                Text(message.date.formatted(date: .abbreviated, time: .shortened))
                    .sans(10)
                    .foregroundStyle(Theme.time)
            }
            // Under each other they are as wide as their words.
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .contentShape(Rectangle())
    }
}
