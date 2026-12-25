import CoreGraphics
import PDFKit
import UsualMailKit

/// A mail as a PDF on A4, for one that is itself the receipt: over it who it is from, to whom and when, then the mail as
/// the app shows it, its words selectable and its links leading where they do there. The two are pages of their own
/// (`PaperPage`), put together on the paper: a mail can style itself, but not what stands over it, nor stand over that.
@MainActor
struct MailPrinter {
    /// A4 as a page of the web is laid out, 96 pixels to the inch, and its margin; and in a PDF's points, 72 to the inch.
    static let page = CGSize(width: 794, height: 1123)
    static let margin: CGFloat = 48
    static let paper = CGSize(width: 595, height: 842)

    private let message: Message
    private let client: APIClient
    private let timeZone: TimeZone
    private let patience: Duration

    init(_ message: Message, client: APIClient, timeZone: TimeZone = .current, patience: Duration = .seconds(20)) {
        self.message = message
        self.client = client
        self.timeZone = timeZone
        self.patience = patience
    }

    func pdf() async throws -> Data {
        let head = try await printed(Self.head(of: message, timeZone: timeZone), under: 0).compactMap(\.self)
        let taken = head.last?.height ?? 0
        let mail = try await printed(Self.document(for: message), under: taken)
        var sheets = head.map { [Placed(stretch: $0, top: 0)] }
        // The mail begins under its head.
        if let first = mail.first ?? nil { sheets[sheets.count - 1].append(Placed(stretch: first, top: taken)) }
        sheets += mail.dropFirst().compactMap(\.self).map { [Placed(stretch: $0, top: 0)] }
        return try Self.bound(sheets, title: message.subject)
    }

    private func printed(_ html: String, under taken: CGFloat) async throws -> [PaperPage.Stretch?] {
        let room = CGSize(width: Self.page.width - 2 * Self.margin, height: Self.page.height - 2 * Self.margin)
        let pictures = AttachmentSchemeHandler(client: client, message: message)
        return try await PaperPage(html, room: room, pictures: pictures, patience: patience).stretches(under: taken)
    }

    // MARK: The paper

    /// A stretch, and how far below a sheet's margin it begins.
    private struct Placed {
        let stretch: PaperPage.Stretch
        let top: CGFloat
    }

    private static func bound(_ sheets: [[Placed]], title: String) throws -> Data {
        let data = NSMutableData()
        var box = CGRect(origin: .zero, size: paper)
        let about = [kCGPDFContextTitle: title, kCGPDFContextCreator: "Usual Mail"] as CFDictionary
        guard let consumer = CGDataConsumer(data: data),
            let context = CGContext(consumer: consumer, mediaBox: &box, about)
        else { throw PaperPage.Unprintable() }
        for sheet in sheets {
            context.beginPDFPage(nil)
            for placed in sheet { try draw(placed, in: context) }
            context.endPDFPage()
        }
        context.closePDF()
        return data as Data
    }

    private static func draw(_ placed: Placed, in context: CGContext) throws {
        guard let whole = PDFDocument(data: placed.stretch.pdf), let page = whole.page(at: 0),
            let drawing = page.pageRef
        else { throw PaperPage.Unprintable() }
        let point = paper.width / Self.page.width
        let (scale, size) = (point * placed.stretch.scale, page.bounds(for: .mediaBox))
        let top = paper.height - (margin + placed.top) * point
        let place = CGAffineTransform(translationX: margin * point, y: top - size.height * scale)
            .scaledBy(x: scale, y: scale)
        // A link stands beside the drawing, which has none, and where it is on the paper.
        for link in page.annotations {
            if let url = link.url { context.setURL(url as CFURL, for: link.bounds.applying(place)) }
        }
        context.saveGState()
        context.concatenate(place)
        // What a mail has behind several sheets is drawn whole on each of them.
        context.clip(to: size)
        context.drawPDFPage(drawing)
        context.restoreGState()
    }

    // MARK: The pages

    /// The mail's page (`HTMLMail.document`). One of words alone keeps its lines.
    static func document(for message: Message) -> String {
        var shown = message
        if (message.html ?? "").allSatisfy(\.isWhitespace) {
            shown.html = "<div style=\"white-space:pre-wrap\">\(escaped(message.text ?? ""))</div>"
        }
        return HTMLMail.document(for: shown)
    }

    /// What stands over it.
    static func head(of message: Message, timeZone: TimeZone) -> String {
        let lines = [
            ("From", people([message.from])), ("To", people(message.to)), ("Cc", people(message.cc)),
            ("Date", MessageDetailsWords.date(message.date, timeZone: timeZone)),
        ]
        let subject = message.subject.allSatisfy(\.isWhitespace) ? "(no subject)" : message.subject
        return HTMLMail.page(
            """
            <div style="font-size:13px;line-height:1.5;color:rgba(0,0,0,.6);padding-bottom:20px"><style>
            h1{font-size:19px;line-height:1.3;color:black;margin:0 0 8px}p{margin:0}
            hr{border:0;border-top:1px solid rgba(0,0,0,.15);margin:16px 0 0}
            </style><h1>\(escaped(subject))</h1>\
            \(lines.filter { !$0.1.isEmpty }.map { "<p>\($0.0): \(escaped($0.1))</p>" }.joined())<hr></div>
            """)
    }

    private static func people(_ addresses: [Address]) -> String {
        addresses.map { MessageDetailsWords.Person($0, ownAddresses: []) }
            .map { person in person.name.map { "\($0) <\(person.email)>" } ?? person.email }
            .joined(separator: ", ")
    }

    private static func escaped(_ text: String) -> String {
        text.replacing("&", with: "&amp;").replacing("<", with: "&lt;").replacing(">", with: "&gt;")
    }
}

extension MailStore {
    /// The mail that is a receipt or an invoice itself, as a PDF.
    func printed(_ paper: Paper) async throws -> Data {
        guard let message = await detail(threadID: paper.threadId)?.messages.first(where: { $0.id == paper.messageId })
        else { throw Unfetched() }
        return try await MailPrinter(message, client: apiClient).pdf()
    }

    private struct Unfetched: LocalizedError {
        var errorDescription: String? { PapersSaving.gone }
    }
}
