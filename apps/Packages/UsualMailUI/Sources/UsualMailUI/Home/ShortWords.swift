import UsualMailKit

/// A row's words on Home while Settings' "Short titles" is on (`HomeSection`): what the mail is about in a few words, the
/// server's AI's (`MailThread.gist`), over its sender alone. A mail without them yet, or one nobody has sorted, keeps its
/// subject.
struct ShortWords: Equatable, RowWords {
    static let key = "home.shortTitles"

    let title: String
    let subtitle: String

    init(_ thread: MailThread, inbox: Inbox?) {
        let gist = HomeWords.oneLine(thread.gist ?? "")
        title = !gist.isEmpty ? gist : thread.subject.isEmpty ? "(no subject)" : thread.subject
        subtitle = HomeWords.shownSender(of: thread, inbox: inbox).name ?? thread.sender ?? ""
    }
}
