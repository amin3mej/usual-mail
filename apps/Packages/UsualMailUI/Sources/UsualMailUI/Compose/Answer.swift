import SwiftUI
import UsualMailKit

/// The ways to answer a mail, in the order they are offered: at the foot of the mail, on the bar and in More.
enum Answer: CaseIterable, Hashable, Sendable {
    case reply, replyAll, forward

    var title: String {
        switch self {
        case .reply: "Reply"
        case .replyAll: "Reply all"
        case .forward: "Forward"
        }
    }

    var icon: Icon {
        switch self {
        case .reply: .reply
        case .replyAll: .replyAll
        case .forward: .forward
        }
    }

    /// The composer for it: about the mail an answer to the conversation answers (`ThreadDetail.answered`).
    func target(threadID: String) -> ComposeTarget {
        switch self {
        case .reply: .reply(threadId: threadID)
        case .replyAll: .reply(threadId: threadID, all: true)
        case .forward: .forward(threadId: threadID)
        }
    }

    /// What an open mail offers: answering everyone only where that reaches more people than answering its sender;
    /// nothing for a sender who still waits in Screening, who is let in or blocked first. Until the messages are here
    /// (`detail` nil), answering its sender and passing it on.
    static func offered(on thread: MailThread, detail: ThreadDetail?, in inbox: Inbox?) -> [Answer] {
        guard !thread.screened else { return [] }
        guard let detail, detail.thread.id == thread.id else { return [.reply, .forward] }
        guard let answered = detail.answered else { return [] }
        return answered.hasOthers(in: inbox) ? allCases : [.reply, .forward]
    }
}

extension MailStore {
    /// The thread of the mail open under `id`: from the lists, else the open thread's own copy, as a done mail, which only
    /// search finds, is in no list.
    func openMail(_ id: String?) -> MailThread? {
        guard let id else { return nil }
        return lists.thread(id: id) ?? (openThread?.thread.id == id ? openThread?.thread : nil)
    }

    /// The answers `mail` offers here; none where nothing can be written.
    func answers(to mail: MailThread?) -> [Answer] {
        guard canWrite, let mail else { return [] }
        return Answer.offered(on: mail, detail: openThread, in: lists.inbox(id: mail.inboxId))
    }
}

/// Reply, Reply all and Forward at the foot of an open mail: words on the page, with nothing behind or round them (the
/// owner's words of 2026-12-29: "transparent background", "no border, be text buttons"). After them `translate`, where
/// the server's AI translates, and under them `note`, what there is to say of it; a mail nothing answers, as a stranger's
/// in Screening, has it alone.
struct AnswerButtons: View {
    let thread: MailThread
    let detail: ThreadDetail
    let inbox: Inbox?
    var translate: TranslateButton? = nil
    var note: String? = nil
    @Environment(\.compose) private var compose

    var body: some View {
        let offered = compose == nil ? [] : Answer.offered(on: thread, detail: detail, in: inbox)
        if !offered.isEmpty || translate != nil {
            VStack(alignment: .leading, spacing: 4) {
                FlowLayout(spacing: 0) {
                    ForEach(offered, id: \.self) { answer in
                        Button {
                            compose?(answer.target(threadID: thread.id))
                        } label: {
                            TextButtonLabel(title: answer.title, icon: answer.icon)
                        }
                        .buttonStyle(PlainControlStyle())
                    }
                    translate
                }
                // The first one's icon is in line with the mail's words.
                .padding(.leading, -TextButtonLabel.inset)
                if let note {
                    Text(verbatim: note)
                        .sans(ComposeType.note)
                        .foregroundStyle(Theme.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                        .transition(.blurReveal)
                }
            }
            .animation(Motion.reveal, value: note)
        }
    }
}

/// A button in words alone: its icon and title on the page's own ground, with a hint of grey under the pointer; as tall as
/// a `PaperButtonLabel`, and pressed as far as `inset` beside its words. While it `waits`, a small progress in its icon's
/// place.
struct TextButtonLabel: View {
    let title: String
    let icon: Icon
    var waits = false
    @Grown private var height = PaperButtonLabel.height
    @Environment(\.isControlHovered) private var hovered

    static let inset: CGFloat = 10

    var body: some View {
        HStack(spacing: 6) {
            icon.view()
                .opacity(waits ? 0 : 1)
                .overlay { if waits { ProgressView().controlSize(.mini) } }
            Text(verbatim: title)
                .sans(PaperButtonLabel.text)
                .foregroundStyle(Theme.ink)
                .wholeLine()
        }
        .padding(.horizontal, Self.inset)
        .frame(minHeight: height)
        .background(Color.black.opacity(hovered ? 0.035 : 0), in: RoundedRectangle(cornerRadius: 10))
        .contentShape(Rectangle())
        .touchRoom()
    }
}

/// A button on the page itself: white with a hairline, its icon and words, a little darker under the pointer; as tall
/// as a finger needs on the iPhone.
struct PaperButtonLabel: View {
    let title: String
    var icon: Icon? = nil
    var ink = Theme.ink
    @Grown private var height = PaperButtonLabel.height
    @Environment(\.isControlHovered) private var hovered

    #if os(iOS)
        static let height: CGFloat = 40
        static let text: CGFloat = 14
    #else
        static let height: CGFloat = 30
        static let text: CGFloat = 12
    #endif

    var body: some View {
        // A capsule around one line.
        let shape = RoundedRectangle(cornerRadius: height / 2)
        HStack(spacing: 6) {
            icon?.view(tint: icon?.isGrey == true ? Theme.icon : nil)
            Text(verbatim: title)
                .sans(Self.text)
                .foregroundStyle(ink)
                .wholeLine()
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 5)
        .frame(minHeight: height)
        .background(.white, in: shape)
        .background(Color.black.opacity(hovered ? 0.06 : 0), in: shape)
        .overlay(shape.stroke(Theme.hairline, lineWidth: 1))
        .contentShape(shape)
        .touchRoom()
    }
}
