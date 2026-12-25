import SwiftUI
import UsualMailKit

/// Writes a new mail: a round glass button over the wallpaper, at the Mac card's right, across from search, and beside
/// search in the iPhone's top row over the lists (the owner's words of 2026-12-24: "move the (write new email) button
/// to top next to search button"; it was in the card's bottom corner). From the inbox whose profile shows; from "All
/// inboxes" the composer asks which company is writing.
struct WriteButton: View {
    let inboxId: String?
    @Environment(\.compose) private var compose

    var body: some View {
        if let compose {
            Button {
                compose(.new(inboxId: inboxId))
            } label: {
                RailIcon(icon: .write, size: ControlSize.icon)
                    .glassControl()
                    .contentShape(Circle())
            }
            .buttonStyle(PlainControlStyle())
            .keyTooltip("New mail", "C", menu: "⌘N")
            .accessibilityLabel("New mail")
            .largeContent("New mail", .write)
            .barTextSize()
        }
    }
}

#if os(iOS)
    /// Answers the open mail, in the card's bottom corner, where a thumb is: a tap replies, a longer press offers
    /// everyone and forwarding too. The row at the card's foot is full with the mail's other buttons.
    struct ReplyButton: View {
        let mail: MailThread
        let answers: [Answer]
        @Environment(\.compose) private var compose

        var body: some View {
            if let compose {
                Menu {
                    ForEach(answers, id: \.self) { answer in
                        Button {
                            compose(answer.target(threadID: mail.id))
                        } label: {
                            Text(verbatim: answer.title)
                            answer.icon.menuImage
                        }
                    }
                } label: {
                    CornerButton(icon: .reply)
                } primaryAction: {
                    compose(Answer.reply.target(threadID: mail.id))
                }
                .menuOrder(.fixed)
                .buttonStyle(.plain)
                .accessibilityLabel(Answer.reply.title)
            }
        }
    }

    /// The round glass of the card's corner, larger than the bars' buttons. It lies over the mail, not the wallpaper,
    /// so its glass is white enough to read there.
    struct CornerButton: View {
        let icon: Icon

        static let side: CGFloat = 52
        /// How far what scrolls ends above its foot, so the button never covers its last line.
        static let room: CGFloat = side + 10

        var body: some View {
            icon.view(size: 22)
                .barTextSize()
                .frame(width: Self.side, height: Self.side)
                .glassEffect(.regular.tint(.white.opacity(0.6)).interactive(), in: Circle())
                .contentShape(Circle())
        }
    }
#endif
