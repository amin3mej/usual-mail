import Foundation
import UsualMailKit

/// The words for a month's receipts and invoices: the sheet's, and the names of the folder and of what is in it.
enum PapersWords {
    static let title = "A month's receipts and invoices"
    /// The button on the Receipts tab; the Mac's menu has it in capitals.
    static let open = "Save a month's receipts…"
    static let menu = "Save a Month's Receipts…"
    static let explained = "One folder with an inbox's receipts and invoices of a month, and a list of the amounts"

    // MARK: One of them

    /// Who it is from: the company as the AI read it, else the sender.
    static func party(_ paper: Paper) -> String {
        let party = HomeWords.oneLine(paper.payment?.party ?? "")
        return party.isEmpty ? HomeWords.oneLine(paper.from.displayName) : party
    }

    /// "€1,240.00", "-€12.00" for money that came back; nil where the mail said none.
    static func amount(_ paper: Paper, locale: Locale = .current) -> String? {
        signed(paper).map { PaymentWords.amount($0, locale: locale) }
    }

    /// Its amount, under zero for a refund. A zero is no amount, as on the tab (`PaymentWords`).
    static func signed(_ paper: Paper) -> Payment.Amount? {
        guard let payment = paper.payment, var amount = payment.amount, amount.minor != 0 else { return nil }
        if payment.refund { amount.minor.negate() }
        return amount
    }

    /// "15 Nov · October's bean delivery"; the subject where the mail doesn't say what for.
    static func about(_ paper: Paper, timeZone: TimeZone = .current) -> String {
        let what = HomeWords.oneLine(paper.payment?.what ?? "")
        return "\(CalendarDay(paper.date, in: timeZone).dayMonth) · \(what.isEmpty ? subject(paper) : what)"
    }

    static func brings(_ paper: Paper) -> String {
        switch paper.files.count {
        case 0: "The mail"
        case 1: "1 file"
        case let files: "\(files) files"
        }
    }

    static func subject(_ paper: Paper) -> String {
        let subject = HomeWords.oneLine(paper.subject)
        return subject.isEmpty ? "(no subject)" : subject
    }

    // MARK: All of them

    /// "2 invoices and 3 receipts".
    static func count(_ papers: [Paper]) -> String {
        let invoices = papers.count { $0.category == .invoice }
        let receipts = papers.count - invoices
        let words = [(invoices, "invoice"), (receipts, "receipt")].filter { $0.0 > 0 }
            .map { "\($0) \($1)\($0 == 1 ? "" : "s")" }
        return words.joined(separator: " and ")
    }

    static func none(in month: Month) -> String { "No receipts or invoices in \(month.name)." }

    /// "One folder: 3 files, 2 mails as PDFs and a list of the amounts."
    static func contents(_ papers: [Paper]) -> String {
        let files = papers.map(\.files.count).reduce(0, +)
        let mails = papers.count { $0.files.isEmpty }
        let words = [
            files == 0 ? nil : files == 1 ? "1 file" : "\(files) files",
            mails == 0 ? nil : mails == 1 ? "1 mail as a PDF" : "\(mails) mails as PDFs",
        ].compactMap(\.self)
        return "One folder: \(words.joined(separator: ", ")) and a list of the amounts."
    }

    /// What may be missing from `month`, a sentence for each reason.
    static func missing(
        _ missing: PapersMissing, in month: Month, ai: AiState? = nil, timeZone: TimeZone = .current
    ) -> [String] {
        var notes: [String] = []
        switch missing.screened {
        case 0: break
        case 1: notes.append("1 more is from a sender who waits in Screening.")
        case let screened: notes.append("\(screened) more are from senders who wait in Screening.")
        }
        let sorts = ai == .notSetUp ? " AI sorts mail once it's set up on your server." : ""
        switch missing.unsorted {
        case 0: break
        case 1: notes.append("1 mail of this month isn't sorted, so it isn't here if it's a receipt.\(sorts)")
        case let unsorted:
            notes.append(
                "\(unsorted) mails of this month aren't sorted, so any receipts among them aren't here.\(sorts)")
        }
        if let since = missing.heldSince, since > month.time(in: timeZone).lowerBound {
            let day = CalendarDay(since, in: timeZone)
            notes.append(
                "Your server has mail from \(day.dayMonth) \(day.year) on. What came before is only in the mailbox.")
        }
        return notes
    }

    // MARK: What is saved

    /// "Northwind Studio, November 2026".
    static func folder(_ inbox: String, _ month: Month) -> String { "\(inbox), \(month.name)" }

    /// "2026-11-15 Kestrel Roasters, Invoice-2026-118.pdf", so that by name they are in the order they came.
    static func name(_ file: MailFile, of paper: Paper, timeZone: TimeZone = .current) -> String {
        "\(start(paper, timeZone)), \(file.name)"
    }

    /// "2026-11-14 Lumen Outdoor, Your refund.pdf": a mail that brought no file.
    static func name(of paper: Paper, timeZone: TimeZone = .current) -> String {
        "\(start(paper, timeZone)), \(subject(paper)).pdf"
    }

    private static func start(_ paper: Paper, _ timeZone: TimeZone) -> String {
        "\(date(paper, timeZone)) \(party(paper).prefix(60))"
    }

    /// "2026-11-15".
    static func date(_ paper: Paper, _ timeZone: TimeZone) -> String {
        let day = CalendarDay(paper.date, in: timeZone)
        return String(format: "%04d-%02d-%02d", day.year, day.month, day.day)
    }

    // MARK: Saving

    static func fetching(_ done: Int, of all: Int) -> String { "Fetching \(done) of \(all)…" }

    static func saved(_ folder: URL) -> String { "Saved in Downloads: “\(folder.lastPathComponent)”." }

    /// What didn't come, a sentence for each reason: "“Invoice.pdf” and the mail from Lumen Outdoor didn't come. Can't
    /// reach your server."
    static func missed(_ missed: [PapersSaving.Missed]) -> [String] {
        var reasons: [String] = []
        for one in missed where !reasons.contains(one.why) { reasons.append(one.why) }
        return reasons.map { why in
            let names = missed.filter { $0.why == why }.map(\.name)
            let shown =
                switch names.count {
                case 1: names[0]
                case 2: "\(names[0]) and \(names[1])"
                default: "\(names[0]), \(names[1]) and \(names.count - 2) more"
                }
            return "\(shown) didn't come. \(why)"
        }
    }

    /// One that didn't come, in those sentences.
    static func missed(_ piece: PapersSaving.Piece) -> String {
        piece.file.map { "“\($0.name)”" } ?? "the mail from \(party(piece.paper))"
    }

    /// Its place in the list, saved without it.
    static func left(_ piece: PapersSaving.Piece) -> String { "\(piece.file?.name ?? "The mail") (not saved)" }
}
