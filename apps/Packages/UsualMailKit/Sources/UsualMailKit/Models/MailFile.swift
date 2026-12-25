import Foundation
import UniformTypeIdentifiers

/// A file that came with a mail, and which mail it came with.
public struct MailFile: Identifiable, Hashable, Sendable {
    public let messageId: String
    public let inboxId: String
    public let meta: AttachmentMeta
    /// Who sent the mail, when, and whether the inbox itself did.
    public let from: Address
    public let date: Date
    public let outgoing: Bool

    public init(_ meta: AttachmentMeta, in message: Message) {
        messageId = message.id
        inboxId = message.inboxId
        self.meta = meta
        from = message.from
        date = message.date
        outgoing = message.outgoing
    }

    /// A file of a receipt or an invoice.
    init(_ meta: AttachmentMeta, of paper: Paper) {
        messageId = paper.messageId
        inboxId = paper.inboxId
        self.meta = meta
        from = paper.from
        date = paper.date
        outgoing = false
    }

    public var id: String { "\(messageId)/\(meta.id)" }

    /// Its name, safe to show and to write (`safeName`). One without a name is called after its type.
    public var name: String {
        let kind = UTType(mimeType: meta.mimeType)?.preferredFilenameExtension
        return Self.safeName(meta.filename, fallback: kind.map { "Attachment.\($0)" } ?? "Attachment")
    }

    /// By its type, or by its ending when its sender only said "some bytes".
    public var isPicture: Bool {
        let ending = UTType(filenameExtension: (name as NSString).pathExtension)
        return meta.mimeType.lowercased().hasPrefix("image/") || ending?.conforms(to: .image) == true
    }

    /// A mail's own signature (S/MIME, PGP), which mail programs check and nobody opens.
    public static func isSignature(_ meta: AttachmentMeta) -> Bool {
        ["application/pkcs7-signature", "application/x-pkcs7-signature", "application/pgp-signature"]
            .contains(meta.mimeType.lowercased())
    }

    /// The most bytes a name takes on disk, room left for a " 2" (the file system takes 255).
    private static let longestName = 200

    /// Characters that turn the text after them round, which can make "invoice\u{202E}fdp.exe" read as "invoiceexe.pdf".
    private static let turning: Set<Unicode.Scalar> = [
        "\u{061C}", "\u{200E}", "\u{200F}", "\u{202A}", "\u{202B}", "\u{202C}", "\u{202D}", "\u{202E}", "\u{2066}",
        "\u{2067}", "\u{2068}", "\u{2069}",
    ]

    /// A file name that stays inside its folder and says what the file is: on one line, no path separators, no leading
    /// dots, nothing that turns the text round, not empty, and not too long, cut before its ending.
    static func safeName(_ name: String, fallback: String) -> String {
        var cleaned = String.UnicodeScalarView()
        for scalar in name.unicodeScalars where !turning.contains(scalar) {
            let unsafe =
                "/\\:".unicodeScalars.contains(scalar) || scalar.properties.generalCategory == .control
                || scalar.properties.generalCategory == .lineSeparator
                || scalar.properties.generalCategory == .paragraphSeparator
            cleaned.append(unsafe ? "_" : scalar)
        }
        let trimmed = String(cleaned).trimmingCharacters(in: .whitespaces).drop { $0 == "." }
        guard !trimmed.isEmpty else { return fallback }
        let (stem, ending) = parts(of: String(trimmed))
        var short = stem
        while short.utf8.count + ending.utf8.count > longestName, !short.isEmpty { short.removeLast() }
        return short + ending
    }

    /// "Report.final.pdf" as "Report.final" and ".pdf"; a very long ending is no ending.
    static func parts(of name: String) -> (stem: String, ending: String) {
        guard let dot = name.lastIndex(of: "."), dot != name.startIndex, name[dot...].utf8.count <= 20 else {
            return (name, "")
        }
        return (String(name[..<dot]), String(name[dot...]))
    }
}
