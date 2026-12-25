import Foundation
import Testing

@testable import UsualMailKit
@testable import UsualMailUI

/// What a month's receipts and invoices are called (`PapersWords`), and the list of their amounts (`PapersList`).
struct PapersWordsTests {
    private let gb = Locale(identifier: "en_GB")
    private let november = Month(year: 2026, month: 11)

    private func paid(
        _ minor: Int, _ currency: String = "EUR", party: String? = "Kestrel Roasters", refund: Bool = false,
        what: String? = nil
    ) -> Payment {
        Payment(party: party, amount: .init(minor: minor, currency: currency), refund: refund, what: what)
    }

    // MARK: One of them

    @Test func whoItIsFromHowMuchAndWhatFor() {
        let invoice = Paper.made(
            "msg_1", from: Address(name: "Quickbill", email: "no-reply@quickbill.example"),
            payment: paid(124_000, party: "Kestrel\n Roasters ", what: "October's\nbeans"))
        #expect(PapersWords.party(invoice) == "Kestrel Roasters")
        #expect(PapersWords.amount(invoice, locale: gb) == "€1,240.00")
        #expect(PapersWords.about(invoice, timeZone: .gmt) == "15 Nov · October's beans")
        #expect(PapersWords.amount(.refund(), locale: gb) == "-€12.00")
        // Not read yet: the sender and the subject.
        let unread = Paper.made("msg_2", subject: "Your\ninvoice")
        #expect(PapersWords.party(unread) == "Kestrel Roasters" && PapersWords.amount(unread) == nil)
        #expect(PapersWords.about(unread, timeZone: .gmt) == "15 Nov · Your invoice")
        let bare = Paper.made(
            "msg_3", from: Address(email: "till@shop.example"), subject: " ", payment: paid(0, party: " "))
        #expect(PapersWords.party(bare) == "till@shop.example")
        #expect(PapersWords.amount(bare) == nil, "a zero is no amount")
        #expect(PapersWords.about(bare, timeZone: .gmt) == "15 Nov · (no subject)")
        // The day where the person is.
        let night = Paper.made("msg_4", on: "2026-11-30T23:30:00Z")
        #expect(PapersWords.about(night, timeZone: TimeZone(secondsFromGMT: 3_600)!).hasPrefix("1 Dec · "))
        #expect(
            [[], ["a.pdf"], ["a.pdf", "b.pdf"]].map { PapersWords.brings(.made("m", files: $0)) } == [
                "The mail", "1 file", "2 files",
            ])
    }

    // MARK: All of them

    @Test func howManyAndWhatTheFolderHolds() {
        let (invoice, receipt) = (Paper.made("msg_1", files: ["a.pdf"]), Paper.refund())
        #expect(PapersWords.count([invoice]) == "1 invoice" && PapersWords.count([receipt, receipt]) == "2 receipts")
        #expect(PapersWords.count([receipt, invoice, invoice]) == "2 invoices and 1 receipt")
        #expect(PapersWords.none(in: november) == "No receipts or invoices in November 2026.")
        #expect(PapersWords.contents([invoice]) == "One folder: 1 file and a list of the amounts.")
        #expect(PapersWords.contents([receipt]) == "One folder: 1 mail as a PDF and a list of the amounts.")
        #expect(
            PapersWords.contents([invoice, .made("msg_2", files: ["b.pdf", "c.pdf"]), receipt, receipt])
                == "One folder: 3 files, 2 mails as PDFs and a list of the amounts.")
    }

    @Test func whatMayBeMissing() throws {
        func words(_ missing: PapersMissing, ai: AiState? = .working) -> [String] {
            PapersWords.missing(missing, in: november, ai: ai, timeZone: .gmt)
        }
        #expect(words(PapersMissing()).isEmpty)
        #expect(words(PapersMissing(screened: 1)) == ["1 more is from a sender who waits in Screening."])
        #expect(words(PapersMissing(screened: 2)) == ["2 more are from senders who wait in Screening."])
        #expect(
            words(PapersMissing(unsorted: 1)) == [
                "1 mail of this month isn't sorted, so it isn't here if it's a receipt."
            ])
        #expect(
            words(PapersMissing(unsorted: 3), ai: .notSetUp) == [
                "3 mails of this month aren't sorted, so any receipts among them aren't here."
                    + " AI sorts mail once it's set up on your server."
            ])
        // Only where the server's mail begins within the month or after it.
        let begins = try Date("2026-11-01T00:00:00Z", strategy: .iso8601)
        #expect(words(PapersMissing(heldSince: begins)).isEmpty)
        #expect(words(PapersMissing(screened: 1, heldSince: begins.addingTimeInterval(86_400 * 4))).count == 2)
        #expect(
            words(PapersMissing(heldSince: begins.addingTimeInterval(86_400 * 4))) == [
                "Your server has mail from 5 Nov 2026 on. What came before is only in the mailbox."
            ])
    }

    // MARK: What is saved

    @Test func theFolderAndItsFilesAreInTheOrderTheyCame() throws {
        #expect(PapersWords.folder("Harbor & Pine", november) == PapersBench.name)
        let invoice = Paper.made("msg_1", payment: paid(124_000), files: ["Invoice-118.pdf"])
        let file = try #require(invoice.mailFiles.first)
        #expect(PapersWords.name(file, of: invoice, timeZone: .gmt) == "2026-11-15 Kestrel Roasters, Invoice-118.pdf")
        #expect(
            PapersWords.name(of: .refund(), timeZone: .gmt)
                == "2026-11-14 Lumen Outdoor, Your refund for order 5512.pdf")
        let early = Paper.made("msg_3", on: "2026-11-05T10:00:00Z", subject: "Beans")
        #expect(PapersWords.name(of: early, timeZone: .gmt) == "2026-11-05 Kestrel Roasters, Beans.pdf")
        // Somebody's whole sentence for a name leaves room for the file's own.
        let long = Paper.made("msg_2", from: Address(name: String(repeating: "long ", count: 40), email: "a@b.example"))
        #expect(PapersWords.name(of: long, timeZone: .gmt).count < 11 + 60 + 30)
    }

    @Test func whatDidntComeIsNamedOnceAReason() {
        let invoice = Paper.made("msg_1", files: ["Invoice.pdf"])
        #expect(PapersSaving.Piece.all(of: invoice).map(PapersWords.missed) == ["“Invoice.pdf”"])
        #expect(PapersSaving.Piece.all(of: .refund()).map(PapersWords.missed) == ["the mail from Lumen Outdoor"])
        func missed(_ names: String..., why: String = "Can't reach your server.") -> [PapersSaving.Missed] {
            names.map { PapersSaving.Missed(name: $0, why: why) }
        }
        #expect(PapersWords.missed(missed("“A”")) == ["“A” didn't come. Can't reach your server."])
        #expect(PapersWords.missed(missed("“A”", "“B”")) == ["“A” and “B” didn't come. Can't reach your server."])
        #expect(
            PapersWords.missed(missed("“A”", "“B”") + missed("“C”", why: "It's gone.") + missed("“D”", "“E”"))
                == [
                    "“A”, “B” and 2 more didn't come. Can't reach your server.", "“C” didn't come. It's gone.",
                ])
    }

    // MARK: The list

    private func list(_ lines: [PapersList.Line], _ locale: String) -> [String] {
        let data = PapersList.csv(lines, timeZone: .gmt, locale: Locale(identifier: locale))
        return String(decoding: data, as: UTF8.self).components(separatedBy: "\r\n")
    }

    @Test func aSpreadsheetTakesTheList() {
        var due = paid(124_000, what: "October's beans, whole")
        (due.state, due.dueDate) = (.due, "2026-11-30")
        let lines = [
            PapersList.Line(paper: .refund(), files: ["Refund.pdf"]),
            .init(paper: .made("msg_1", payment: due, files: ["a", "b"]), files: ["Invoice.pdf", "Terms.pdf"]),
            .init(paper: .made("msg_2", subject: "The \"new\" price"), files: ["Price.pdf"]),
        ]
        #expect(
            list(lines, "en_GB") == [
                "\u{FEFF}Date,Type,From,What for,Amount,Currency,Status,Due,Files,Subject,Address",
                "2026-11-14,Receipt,Lumen Outdoor,The returned rain jacket,-12.00,EUR,Refunded,,Refund.pdf,"
                    + "Your refund for order 5512,orders@lumenoutdoor.example",
                "2026-11-15,Invoice,Kestrel Roasters,\"October's beans, whole\",1240.00,EUR,To be paid,2026-11-30,"
                    + "Invoice.pdf; Terms.pdf,Invoice 2026-118,accounts@kestrel.example",
                // Nobody read it: nothing is said of the money.
                "2026-11-15,Invoice,Kestrel Roasters,,,,,,Price.pdf,\"The \"\"new\"\" price\",accounts@kestrel.example",
                "",
            ])
    }

    /// Where a number has a comma, the cells are apart by a semicolon, and a cell that has one is quoted.
    @Test func whereANumberHasACommaItHasOneHere() {
        let line = PapersList.Line(paper: .made("msg_1", payment: paid(124_050)), files: ["One.pdf", "Two.pdf"])
        #expect(
            list([line], "de_DE")[1]
                == "2026-11-15;Invoice;Kestrel Roasters;;1240,50;EUR;;;\"One.pdf; Two.pdf\";Invoice 2026-118;"
                + "accounts@kestrel.example")
        let yen = Paper.made("msg_1", category: .receipt, payment: paid(1_200, "JPY", refund: true))
        #expect(list([.init(paper: yen, files: [])], "en_GB")[1].contains(",-1200,JPY,Refunded,"))
    }

    /// A sender's words are never worked out as a formula.
    @Test func wordsAreNoFormula() {
        let sender = Address(name: "=HYPERLINK(\"https://a.example\")", email: "+pay@shop.example")
        let paper = Paper.made("msg_1", from: sender, subject: "@SUM(A1)", payment: paid(500, party: nil, what: "-1+2"))
        let line = list([.init(paper: paper, files: ["=1.pdf"])], "en_GB")[1]
        #expect(
            line
                == "2026-11-15,Invoice,\"'=HYPERLINK(\"\"https://a.example\"\")\",'-1+2,5.00,EUR,,,'=1.pdf,'@SUM(A1),"
                + "'+pay@shop.example")
    }

    /// Swift takes a sign and the combining mark behind it for one character, a spreadsheet doesn't.
    @Test func aMarkBehindASignHidesNothing() {
        let sender = Address(name: "a,\u{301} \"\u{301}b", email: "a@shop.example")
        let paper = Paper.made(
            "msg_1", from: sender, subject: "=\u{301}1+1", payment: paid(500, party: nil, what: "＝1+1"))
        #expect(
            list([.init(paper: paper, files: ["+\u{301},\u{301}a"])], "en_GB")[1]
                == "2026-11-15,Invoice,\"a,\u{301} \"\"\u{301}b\",'＝1+1,5.00,EUR,,,\"'+\u{301},\u{301}a\",'=\u{301}1+1,a@shop.example"
        )
    }
}
