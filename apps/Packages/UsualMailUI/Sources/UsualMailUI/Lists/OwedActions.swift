import SwiftUI
import UsualMailKit

/// What a row on either of To reply's lists of answers owed offers beside it (docs/contract-answers.md): "Reply" to a
/// person who waits for the reader, or "Nudge" to the people the reader waits for, which opens the composer; and a
/// check, "No reply needed", which takes the row off its list until newer mail comes into the conversation.
struct OwedActions: View {
    let threadID: String
    let side: AnswerOwedBy
    @Environment(MailStore.self) private var store
    @Environment(\.compose) private var compose

    var body: some View {
        HStack(spacing: 6) {
            if let compose {
                Button {
                    compose(Self.target(threadID: threadID, side: side))
                } label: {
                    OwedReplyLabel(title: OwedWords.reply(side))
                }
                .buttonStyle(PlainControlStyle())
            }
            Button {
                Task { await store.perform(.noAnswer, on: [threadID]) }
            } label: {
                TaskCheckLabel()
            }
            .buttonStyle(PlainControlStyle())
            .tooltip(OwedWords.settled, edge: .leading)
            .accessibilityLabel(OwedWords.settled)
        }
        .barTextSize()
    }

    /// The composer for it: an answer to the person who wrote, or another mail under the inbox's own, to everyone that
    /// went to.
    static func target(threadID: String, side: AnswerOwedBy) -> ComposeTarget {
        side == .them ? .nudge(threadId: threadID) : .reply(threadId: threadID)
    }
}

/// The row's small reply button: words in a faint capsule, darker under the pointer; larger on the iPhone, for a finger.
/// As wide on either list, so the days beside it line up down the page.
private struct OwedReplyLabel: View {
    let title: String
    @Environment(\.isControlHovered) private var hovered

    #if os(iOS)
        static let height: CGFloat = 34
        static let text: CGFloat = 13
        static let inset: CGFloat = 13
    #else
        static let height: CGFloat = 24
        static let text: CGFloat = 12
        static let inset: CGFloat = 10
    #endif

    var body: some View {
        ZStack {
            // The widest of the two words sets the button's width.
            ForEach(AnswerOwedBy.known, id: \.self) { Text(verbatim: OwedWords.reply($0)).hidden() }
            Text(verbatim: title).foregroundStyle(Theme.ink)
        }
        .sans(Self.text, weight: .medium)
        .lineLimit(1)
        .fixedSize()
        .padding(.horizontal, Self.inset)
        .grownFrame(height: Self.height)
        .background(Color.black.opacity(hovered ? 0.1 : 0.05), in: Capsule())
        .contentShape(Capsule())
        .touchRoom()
    }
}

/// The words about answers owed, one set for the lists, the menus and the undo strip.
enum OwedWords {
    /// What takes a mail off either list.
    static let settled = "No reply needed"

    static func reply(_ side: AnswerOwedBy) -> String {
        side == .them ? "Nudge" : "Reply"
    }

    /// How long the mail has waited, by the days on the person's calendar: "1 day", "12 days".
    static func waited(since date: Date, now: Date, timeZone: TimeZone) -> String {
        let days = max(1, -CalendarDay(date, in: timeZone).days(from: CalendarDay(now, in: timeZone)))
        return days == 1 ? "1 day" : "\(days) days"
    }
}
