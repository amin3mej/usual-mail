import Foundation

// Mirrors of `core/src/papers.ts`: an inbox's receipts and invoices of some time (docs/contract-papers.md). Person only.

/// One mail that is a receipt or an invoice. A thread may hold several.
public struct Paper: Codable, Hashable, Sendable, Identifiable {
    public var messageId: String
    public var threadId: String
    public var inboxId: String
    /// The mail's own date.
    public var date: Date
    public var from: Address
    public var subject: String
    /// `receipt` or `invoice`.
    public var category: Category
    /// What the server's AI read, as far as it is about this mail: its party alone where another mail says the amount.
    /// Nil until the thread has been read.
    public var payment: Payment?
    /// The files it brought. None: the mail itself is the paper.
    public var files: [AttachmentMeta]

    public init(
        messageId: String, threadId: String, inboxId: String, date: Date, from: Address, subject: String,
        category: Category, payment: Payment? = nil, files: [AttachmentMeta] = []
    ) {
        self.messageId = messageId
        self.threadId = threadId
        self.inboxId = inboxId
        self.date = date
        self.from = from
        self.subject = subject
        self.category = category
        self.payment = payment
        self.files = files
    }

    public var id: String { messageId }

    /// Its files, to fetch.
    public var mailFiles: [MailFile] { files.map { MailFile($0, of: self) } }

    /// Whether a mail's file is kept with a receipt or an invoice: any but a picture in the mail's text and what mail
    /// programs add by themselves (`isPaperFile` in core).
    static func keeps(_ file: AttachmentMeta) -> Bool {
        !file.inline && !added.contains(file.mimeType.lowercased())
    }

    private static let added: Set = [
        "application/pkcs7-signature", "application/x-pkcs7-signature", "application/pgp-signature",
        "application/pgp-keys", "application/ics", "text/calendar", "text/vcard", "text/x-vcard", "text/directory",
        "message/delivery-status", "message/disposition-notification",
    ]
}

/// Mail of that time that may be a receipt or an invoice and isn't in the list.
public struct PapersMissing: Codable, Hashable, Sendable {
    /// Threads that are one, from senders nobody has let in.
    public var screened: Int
    /// Threads nobody has sorted.
    public var unsorted: Int
    /// When the oldest mail the server took from the mailbox is from; nil when it took none.
    public var heldSince: Date?

    public init(screened: Int = 0, unsorted: Int = 0, heldSince: Date? = nil) {
        self.screened = screened
        self.unsorted = unsorted
        self.heldSince = heldSince
    }
}

/// Some of an inbox's papers, in no order of their dates; none, now and then, with more to come.
public struct PapersPage: Codable, Hashable, Sendable {
    public var items: [Paper]
    public var nextCursor: String?
    /// On the first page.
    public var missing: PapersMissing?

    public init(items: [Paper], nextCursor: String? = nil, missing: PapersMissing? = nil) {
        self.items = items
        self.nextCursor = nextCursor
        self.missing = missing
    }
}
