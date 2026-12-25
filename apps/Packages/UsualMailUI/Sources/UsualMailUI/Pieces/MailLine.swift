import SwiftUI

/// The parts of a mail on the classic inbox's line and on search's (`InboxRow`, `SearchHitRow`, `RemoteHitRow`), laid
/// out for the screen and the text size. On the Mac, one line, Gmail's way: the avatar, the sender in a column of its
/// own so subjects line up, the quiet word for where it is filed, the subject, and at the end the attachment mark and
/// the date. On the iPhone, where one line leaves the subject a few letters (seen in the simulator, 2026-11-20), two:
/// the sender with the mark and the date at the end, and under it the quiet word and the subject. Where the text is too
/// large for either (`stacksLines`), the parts stand under each other, beside the avatar.
struct MailLine<Lead: View, Sender: View, Label: View, Subject: View, Trailing: View>: View {
    @ViewBuilder var avatar: Lead
    @ViewBuilder var sender: Sender
    /// The quiet word, with its own space after it; nothing when the row has none.
    @ViewBuilder var label: Label
    @ViewBuilder var subject: Subject
    /// The attachment mark and the date (`MailLineEnd`), each with its own space.
    @ViewBuilder var trailing: Trailing
    @Environment(\.stacksLines) private var stacks

    var body: some View {
        if stacks {
            stack
        } else if Pointer.exists {
            line
        } else {
            twoLines
        }
    }

    private var line: some View {
        HStack(spacing: 0) {
            avatar
                .padding(.trailing, 8)
            sender
                .grownFrame(width: MailLineLayout.senderWidth, alignment: .leading)
                .padding(.trailing, 12)
            label
            subject
            trailing
        }
        .grownFrame(height: Avatar.side)
    }

    private var twoLines: some View {
        HStack(alignment: .top, spacing: 8) {
            avatar
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 0) {
                    sender
                    Spacer(minLength: 0)
                    trailing
                }
                .grownFrame(height: Avatar.side)
                HStack(spacing: 0) {
                    label
                    subject
                }
            }
        }
    }

    private var stack: some View {
        HStack(alignment: .top, spacing: 8) {
            avatar
            VStack(alignment: .leading, spacing: 4) {
                sender
                FlowLayout(spacing: 0) {
                    label
                    trailing
                }
                subject
            }
        }
    }
}

enum MailLineLayout {
    /// The sender's column on the Mac, so subjects line up.
    static let senderWidth: CGFloat = 160
}

/// Who a mail is from and how many messages it holds, at the start of its line.
struct MailLineSender: View {
    let name: String
    let count: String?
    /// Unread, the classic way.
    let strong: Bool

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 4) {
            Text(verbatim: name)
                .sans(12, weight: strong ? .semibold : .regular)
                .foregroundStyle(strong ? Theme.ink : Theme.secondary)
                .lines(1)
                .truncationMode(.tail)
            if let count {
                Text(verbatim: count)
                    .sans(10)
                    .foregroundStyle(Theme.time)
                    .fixedSize()
            }
        }
    }
}

/// The attachment mark and the date at the line's end, or under the sender.
struct MailLineEnd: View {
    let hasAttachments: Bool
    let date: String
    let strong: Bool
    @Environment(\.stacksLines) private var stacks

    var body: some View {
        if hasAttachments {
            Icon.attachment.view(size: 13, tint: Theme.secondary)
                .padding(stacks ? .trailing : .leading, stacks ? 8 : 12)
        }
        Text(verbatim: date)
            .sans(10, weight: strong ? .medium : .regular)
            .foregroundStyle(strong ? Theme.ink : Theme.time)
            .fixedSize()
            .grownFrame(minWidth: stacks ? nil : 52, alignment: .trailing)
            .padding(.leading, stacks ? 0 : 12)
    }
}
