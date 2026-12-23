import Foundation
import UsualMailKit

/// Which files of mail a person is shown.
enum MailFileList {
    /// A message's files: everything attached and every picture its HTML doesn't show, without the signature a mail
    /// program puts there for other mail programs.
    static func files(of message: Message) -> [MailFile] {
        guard !message.attachments.isEmpty else { return [] }
        return InlineParts.listed(message).filter { !MailFile.isSignature($0) }.map { MailFile($0, in: message) }
    }

    /// Every file of a conversation, the newest first, for its one list. Empty when the newest message, which is open,
    /// shows them all by itself. A file sent again with an answer (a logo, the same contract) is there once, as it last
    /// came.
    static func conversation(_ messages: [Message]) -> [MailFile] {
        guard messages.dropLast().contains(where: { !files(of: $0).isEmpty }) else { return [] }
        var seen: Set<Same> = []
        return messages.reversed().flatMap(files(of:)).filter { seen.insert(Same($0)).inserted }
    }

    private struct Same: Hashable {
        let name: String
        let size: Int
        let type: String

        init(_ file: MailFile) {
            name = file.name
            size = file.meta.size
            type = file.meta.mimeType
        }
    }
}

enum FileWords {
    /// "120 KB", "2.4 MB".
    static func size(_ bytes: Int) -> String {
        bytes.formatted(.byteCount(style: .file))
    }

    /// A web page pressed on the Mac, which isn't previewed there (`WebPage`).
    static let webPage =
        "A web page, which can tell its sender that it was opened. Save it to open it in your browser."

    /// The conversation's line: "3 files in this conversation".
    static func count(_ files: Int) -> String {
        files == 1 ? "1 file in this conversation" : "\(files) files in this conversation"
    }

    /// Whose file it is and since when: "Dana Whitfield, 12 Nov 2026".
    static func source(_ file: MailFile, timeZone: TimeZone = .current, locale: Locale = .current) -> String {
        var style = Date.FormatStyle(date: .abbreviated, time: .omitted, locale: locale)
        style.timeZone = timeZone
        return "\(file.outgoing ? "You" : file.from.displayName), \(file.date.formatted(style))"
    }
}
