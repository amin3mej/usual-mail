import AppKit
import PDFKit
import SwiftUI
import Testing

@testable import UsualMailKit
@testable import UsualMailUI

/// A mail as a PDF on A4 (`MailPrinter`), made by a real web view.
@MainActor
struct MailPrinterTests {
    private func message(_ html: String?, text: String? = nil, attachments: [AttachmentMeta] = []) -> Message {
        Message(
            id: "msg_paper", threadId: "thr_paper", inboxId: "inb_harbor",
            from: Address(name: "Cloudbase Hosting", email: "billing@cloudbase.example"),
            to: [Address(email: "jonas@home.example"), Address(name: "Harbor & Pine", email: "books@harbor.example")],
            date: time("2026-11-13T09:12:00Z"), subject: "Your <November> invoice &lt;12&gt;", text: text, html: html,
            attachments: attachments)
    }

    private func time(_ text: String) -> Date { try! Date(text, strategy: .iso8601) }

    private func pdf(
        _ message: Message, patience: Duration = .seconds(20), file: String = #function
    ) async throws -> PDFDocument {
        let client = try await heldStore().apiClient
        let data = try await MailPrinter(message, client: client, timeZone: .gmt, patience: patience).pdf()
        if let folder = ProcessInfo.processInfo.environment["PRINTED_MAILS"] {
            try data.write(to: URL(filePath: folder).appending(path: "\(file.prefix { $0 != "(" }).pdf"))
        }
        return try #require(PDFDocument(data: data))
    }

    private func words(_ pdf: PDFDocument) -> [String] {
        (0..<pdf.pageCount).map { pdf.page(at: $0)?.string ?? "" }
    }

    @Test func aMailIsOnA4UnderWhoItIsFrom() async throws {
        let pdf = try await pdf(message("<p>Thank you. We charged <b>€12.50</b> to your card.</p>"))
        #expect(pdf.pageCount == 1)
        #expect(pdf.page(at: 0)?.bounds(for: .mediaBox) == CGRect(x: 0, y: 0, width: 595, height: 842))
        let words = words(pdf)[0]
        for line in [
            "Your <November> invoice &lt;12&gt;", "From: Cloudbase Hosting <billing@cloudbase.example>",
            "To: jonas@home.example, Harbor & Pine <books@harbor.example>",
            "Date: \(MessageDetailsWords.date(time("2026-11-13T09:12:00Z"), timeZone: .gmt))",
            "We charged €12.50 to your card.",
        ] { #expect(words.contains(line), "\(line) in \(words)") }
        let title = pdf.documentAttributes?[PDFDocumentAttribute.titleAttribute] as? String
        #expect(title == "Your <November> invoice &lt;12&gt;")
    }

    @Test func aLongOneGoesOnWithoutCuttingARow() async throws {
        let rows = (1...70).map {
            "<tr><td style=\"padding:9px\">Item \($0) of the invoice</td><td>€ \($0).00</td></tr>"
        }
        let html = "<table width=\"100%\"><tr><td><table width=\"100%\">\(rows.joined())</table></td></tr></table>"
        let pages = words(try await pdf(message(html)))
        #expect(pages.count == 3)
        // Each of them whole, on one page.
        for item in 1...70 {
            let on = pages.filter { $0.contains("Item \(item) of the invoice") && $0.contains("€ \(item).00") }
            #expect(on.count == 1, "\(item)")
        }
        #expect(pages[0].contains("Item 1 of"))
    }

    /// What a mail has behind all of its words is drawn whole on every page, so it is cut at each page's own part.
    @Test func itsLinksLeadWhereTheyDid() async throws {
        let html = """
            <p>Thank you. <a href="https://cloudbase.example/invoice/12">Download your invoice</a></p>
            <div style="height:1400px"></div>
            <p>Questions? <a href="mailto:help@cloudbase.example">Write to us</a></p>
            """
        let pdf = try await pdf(message(html))
        let links = try (0..<pdf.pageCount).map { number in
            let page = try #require(pdf.page(at: number))
            return page.annotations.map { link in
                "\(page.selection(for: link.bounds)?.string ?? "") -> \(link.url?.absoluteString ?? "")"
            }
        }
        #expect(
            links == [
                ["Download your invoice -> https://cloudbase.example/invoice/12"],
                ["Write to us -> mailto:help@cloudbase.example"],
            ])
    }

    @Test func itsGroundLeavesTheMarginsWhite() async throws {
        let lines = (1...70).map { "<p style=\"margin:0 0 12px\">Line \($0)</p>" }.joined()
        let pdf = try await pdf(message("<div style=\"background:#22543d;color:white\">\(lines)</div>"))
        #expect(pdf.pageCount == 3)
        let size = MailPrinter.paper
        let page = try #require(pdf.page(at: 1)).thumbnail(of: size, for: .mediaBox)
        let picture = try Picture(of: Image(nsImage: page).frame(width: size.width, height: size.height))
        func green(_ y: CGFloat) -> Int {
            picture.count(in: CGRect(x: 100, y: y, width: 300, height: 20)) { $0.green > $0.red + 20 }
        }
        #expect(green(400) > 0 && green(8) == 0 && green(size.height - 28) == 0)
    }

    @Test func aMailLaidOutAsOneTallRowStartsUnderItsHead() async throws {
        let lines = (1...50).map { "<p style=\"margin:0 0 4px\">Line \($0)</p>" }.joined()
        let html = "<table><tr><td style=\"padding-bottom:40px\">\(lines)</td></tr></table>"
        let pages = words(try await pdf(message(html)))
        #expect(pages.count == 2 && pages[0].contains("Line 30") && pages[0].contains("Date:"))
    }

    @Test func nothingTheMailStylesReachesItsHead() async throws {
        let html = """
            <style>div, h1, p, hr { display: none !important; float: right; width: 40px !important }
            div, h1, p { font-size: 60px !important; color: white !important }</style>
            <span>Paid in full</span>
            """
        let words = words(try await pdf(message(html)))[0]
        #expect(words.contains("From: Cloudbase Hosting") && words.contains("Your <November> invoice"), "\(words)")
        #expect(words.contains("Paid in full"))
    }

    /// What a mail would need to say that somebody else sent it, some other day.
    @Test(arguments: [
        """
        <div style="position:absolute;top:0;left:0;width:100%;height:220px;background:white;z-index:9">
        <h1>Another subject</h1></div><p>Thank you.</p>
        """,
        "<style>body{margin-top:-400px!important}</style><h1>Another subject</h1><div style=\"height:600px\"></div>",
        "<div style=\"margin-top:-180px;background:white;position:relative\"><h1>Another subject</h1></div><p>Bye</p>",
        "<div style=\"position:fixed;inset:-300px 0 0;background:white\">Another subject</div><p>Thank you.</p>",
        "</div></div></body><style>html,body{transform:translateY(-300px);background:white}</style><p>Thank you.</p>",
    ]) func aMailDoesNotStandOverItsHead(_ html: String) async throws {
        let plain = try await picture(of: message("<p>Thank you.</p>"))
        let shown = try await picture(of: message(html))
        // Down to the line under the date, both are the same to the pixel.
        let head = CGRect(x: 0, y: 0, width: MailPrinter.paper.width, height: 130)
        #expect(plain.count(in: head) { $0.red < 200 } > 500)
        #expect(shown.count(in: head) { $0.red < 200 } == plain.count(in: head) { $0.red < 200 })
    }

    private func picture(of message: Message) async throws -> Picture {
        let size = MailPrinter.paper
        let page = try #require(try await pdf(message).page(at: 0)).thumbnail(of: size, for: .mediaBox)
        return try Picture(of: Image(nsImage: page).frame(width: size.width, height: size.height))
    }

    /// A mail to hundreds of people: the last sheet of its head has room for the mail's beginning.
    @Test func aLongHeadGoesOnAndTheMailFollowsIt() async throws {
        var message = message("<p>Thank you.</p>")
        message.to = (1...400).map { Address(name: "Guest number \($0)", email: "guest\($0)@home.example") }
        let pages = words(try await pdf(message))
        #expect(pages.count >= 2 && pages[0].contains("Guest number 1 <guest1@"))
        #expect(pages.last?.contains("<guest400@") == true && pages.last?.contains("Thank you.") == true)
        #expect(pages.dropLast().allSatisfy { !$0.contains("Thank you.") })
    }

    /// With no room for its first picture under the head, the mail begins on the next sheet.
    @Test func whatDoesNotFitUnderTheHeadStartsTheNextSheet() async throws {
        let picture = "data:image/svg+xml,%3Csvg xmlns='http://www.w3.org/2000/svg'/%3E"
        let html = "<img src=\"\(picture)\" width=\"300\" height=\"1000\" style=\"display:block\"><p>Below it</p>"
        let pages = words(try await pdf(message(html)))
        #expect(pages.count == 3 && pages[0].contains("Date:") && pages[1].isEmpty && pages[2].contains("Below it"))
    }

    @Test func aWideOneIsMadeSmaller() async throws {
        let html = """
            <div style="overflow-x:auto"><table style="width:1200px;max-width:none"><tr><td>Description</td>
            <td align="right">€1,240.00</td></tr></table></div>
            """
        let pdf = try await pdf(message(html))
        let page = try #require(pdf.page(at: 0))
        let amount = try #require(pdf.findString("€1,240.00", withOptions: .literal).first)
        let place = amount.bounds(for: page)
        #expect(place.maxX < 595 - 30 && place.minX > 400, "\(place)")
        #expect(words(pdf)[0].contains("From: Cloudbase Hosting"))
    }

    @Test func oneOfWordsAloneKeepsItsLines() async throws {
        let words = words(try await pdf(message(nil, text: "Hello,\n\n  Total:  12.50 <EUR>\nBye")))[0]
        #expect(words.contains("Total:") && words.contains("12.50 <EUR>"), "\(words)")
        let lines = words.split(separator: "\n").map { $0.trimmingCharacters(in: .whitespaces) }
        #expect(lines.contains("Hello,") && lines.contains("Bye"), "\(lines)")
    }

    /// The store here never answers, so the picture is on its way for good, and a printer that waited for it would be too.
    /// Its words are there however little patience there is.
    @Test(.timeLimit(.minutes(2))) func itDoesntWaitForeverForAPicture() async throws {
        let logo = AttachmentMeta(
            id: "att_1", filename: "logo.png", mimeType: "image/png", size: 10, inline: true, contentId: "logo")
        let html = "<img src=\"cid:logo\" width=\"100\" height=\"40\"><p>Paid</p>"
        let pdf = try await pdf(message(html, attachments: [logo]), patience: .zero)
        #expect(words(pdf)[0].contains("Paid"))
    }

    @Test func calledOffItStops() async throws {
        let logo = AttachmentMeta(
            id: "att_1", filename: "logo.png", mimeType: "image/png", size: 10, inline: true, contentId: "logo")
        let client = try await heldStore().apiClient
        let printer = MailPrinter(message("<img src=\"cid:logo\">", attachments: [logo]), client: client)
        let work = Task { try await printer.pdf() }
        try await pause(.milliseconds(200))
        work.cancel()
        await #expect(throws: CancellationError.self) { try await work.value }
    }
}
