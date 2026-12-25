import Foundation
import Synchronization
import Testing

@testable import UsualMailKit

/// An inbox's receipts and invoices, as core has them (docs/contract-papers.md).
struct PapersModelTests {
    @Test func thePageDecodesAsCoreHasIt() async throws {
        let transport = StubTransport { _ in
            .raw(
                #"""
                {"items":[
                  {"messageId":"msg_1","threadId":"thr_1","inboxId":"inb_1","date":"2026-11-15T08:12:00Z",
                   "from":{"name":"Kestrel Roasters","email":"billing@kestrel.example"},"subject":"Your invoice",
                   "category":"invoice","payment":{"party":"Kestrel Roasters","amount":{"minor":124000,"currency":"EUR"},
                   "refund":false,"state":"due","dueDate":"2026-11-30","what":"October's bean delivery"},
                   "files":[{"id":"att_1","filename":"Invoice.pdf","mimeType":"application/pdf","size":48211,
                   "inline":false}]},
                  {"messageId":"msg_2","threadId":"thr_2","inboxId":"inb_1","date":"2026-11-14T08:12:00Z",
                   "from":{"email":"shop@shop.example"},"subject":"","category":"receipt","files":[]}],
                 "nextCursor":"more","missing":{"screened":1,"unsorted":2,"heldSince":"2026-10-16T09:00:00Z"}}
                """#)
        }
        let client = APIClient(server: testServer, token: "tok_1", transport: transport)
        let november = Month(year: 2026, month: 11).time(in: .gmt)
        let page = try await client.papers(inboxId: "inb_1", in: november, cursor: "here", limit: 200)
        #expect(page.nextCursor == "more")
        #expect(
            page.missing == PapersMissing(screened: 1, unsorted: 2, heldSince: time("2026-10-16T09:00:00Z")))
        let invoice = page.items[0]
        #expect(invoice.id == "msg_1" && invoice.category == .invoice && invoice.payment?.state == .due)
        #expect(invoice.payment?.amount == .init(minor: 124_000, currency: "EUR"))
        let file = try #require(invoice.mailFiles.first)
        #expect(file.id == "msg_1/att_1" && file.name == "Invoice.pdf" && file.inboxId == "inb_1" && !file.outgoing)
        #expect(file.from == invoice.from && file.date == invoice.date)
        // One nobody has read, whose mail is all there is of it.
        #expect(page.items[1].payment == nil && page.items[1].files.isEmpty && page.items[1].from.name == nil)

        let asked = try #require(transport.lastRequest?.pathAndQuery)
        #expect(asked.hasPrefix("/v1/papers?"))
        for part in [
            "inboxId=inb_1", "after=2026-11-01T00%3A00%3A00Z", "before=2026-12-01T00%3A00%3A00Z", "cursor=here",
            "limit=200",
        ] { #expect(asked.contains(part)) }
    }

    /// A server that takes no mail from the mailbox yet, and a later page.
    @Test func whatIsntThereIsNone() throws {
        func page(_ text: String) throws -> PapersPage {
            try MailJSON.decoder().decode(PapersPage.self, from: Data(text.utf8))
        }
        let first = try page(#"{"items":[],"missing":{"screened":0,"unsorted":0,"heldSince":null}}"#)
        #expect(first.missing == PapersMissing() && first.nextCursor == nil)
        #expect(try page(#"{"items":[],"nextCursor":"n"}"#).missing == nil)
    }

    @Test func whichFilesAreKept() {
        func keeps(_ type: String, inline: Bool = false) -> Bool {
            Paper.keeps(AttachmentMeta(id: "a", filename: "f", mimeType: type, size: 1, inline: inline))
        }
        #expect(keeps("application/pdf") && keeps("image/png") && keeps("application/octet-stream"))
        #expect(!keeps("image/png", inline: true))
        for added in ["Application/PKCS7-Signature", "text/calendar", "text/vcard", "message/delivery-status"] {
            #expect(!keeps(added))
        }
    }

    @Test func aMonthBeginsAndEndsWhereThePersonIs() throws {
        let berlin = try #require(TimeZone(identifier: "Europe/Berlin"))
        let december = Month(year: 2026, month: 12)
        #expect(december.time(in: berlin) == time("2026-11-30T23:00:00Z")..<time("2026-12-31T23:00:00Z"))
        #expect(december.name == "December 2026" && Month(year: 2027, month: 1).name == "January 2027")
        #expect(Month(time("2026-11-30T23:30:00Z"), in: berlin) == december)
        #expect(Month(time("2026-11-30T23:30:00Z"), in: .gmt) == december.back(1))
        #expect(december.back(12) == Month(year: 2025, month: 12) && december.back(-1) == Month(year: 2027, month: 1))
        #expect(Month(year: 2027, month: 1).back(1) == december && Month(year: 2025, month: 12) < december)
        #expect(Month(year: 2026, month: 3) < Month(year: 2026, month: 4))
        #expect(Month("2026-12") == december)
        for text in ["2026-13", "2026-00", "2026-1", "26-12", "2026-12-01", ""] { #expect(Month(text) == nil) }
    }

    @Test func theBooksAreOfTheLastMonthUntilTheMiddleOfAMonth() {
        let november = Month(year: 2026, month: 11)
        #expect(Month.ofBooks(at: time("2026-12-01T00:00:00Z"), in: .gmt) == november)
        #expect(Month.ofBooks(at: time("2026-12-15T23:59:59Z"), in: .gmt) == november)
        #expect(Month.ofBooks(at: time("2026-12-16T00:00:00Z"), in: .gmt) == november.back(-1))
        #expect(Month.ofBooks(at: time("2027-01-02T00:00:00Z"), in: .gmt) == Month(year: 2026, month: 12))
    }
}

/// A month's papers in the store.
@MainActor
struct MonthPapersTests {
    private static let route = "GET /v1/papers"
    private let november = Month(year: 2026, month: 11)

    private func paper(_ id: String, _ date: String) -> Paper {
        Paper(
            messageId: id, threadId: "thr_\(id)", inboxId: "inb_harbor", date: time(date),
            from: Address(name: "Shop", email: "shop@shop.example"), subject: "Receipt", category: .receipt)
    }

    private func store(
        at now: String = "2026-11-16T09:30:00Z", answering handler: @escaping StubTransport.Handler
    ) async throws -> (MailStore, StubTransport) {
        let transport = StubTransport(handler: handler)
        let store = MailStore(
            client: APIClient(server: testServer, token: "tok_1", transport: transport), local: try await .sample(),
            clock: { time(now) })
        await store.loadFromDisk()
        return (store, transport)
    }

    /// Every page of them, though one be empty, in the order of their dates.
    @Test func allOfAMonthComesOldestFirst() async throws {
        let last = [paper("msg_c", "2026-11-20T10:00:00Z"), paper("msg_a", "2026-11-02T10:00:00Z")]
        let first = [paper("msg_d", "2026-11-20T10:00:00Z"), paper("msg_b", "2026-11-12T10:00:00Z")]
        let (store, transport) = try await store { request in
            let query = request.url!.query() ?? ""
            if query.contains("cursor=2") { return .json(PapersPage(items: last)) }
            if query.contains("cursor=1") { return .json(PapersPage(items: [], nextCursor: "2")) }
            return .json(PapersPage(items: first, nextCursor: "1", missing: PapersMissing(screened: 3)))
        }
        let page = try #require(store.monthPapers(of: "inb_harbor", timeZone: .gmt))
        #expect(page.inboxId == "inb_harbor" && page.month == november && page.papers == nil)
        await page.load()
        #expect(page.papers?.map(\.id) == ["msg_a", "msg_b", "msg_c", "msg_d"])
        #expect(page.missing == PapersMissing(screened: 3) && page.failure == nil)
        // As many at once as the server gives.
        #expect(transport.requests.count { $0.pathAndQuery.contains("limit=200") } == 3)
        #expect(transport.requests.count == 3)
    }

    /// The first company there is, without one picked.
    @Test func withoutAnInboxItIsTheFirst() async throws {
        let (store, _) = try await store { _ in .json(PapersPage(items: [])) }
        #expect(store.monthPapers()?.inboxId == store.lists.inboxes.first?.id)
        #expect(store.monthPapers(of: "gone")?.inboxId == store.lists.inboxes.first?.id)
        #expect(store.monthPapers(of: "inb_harbor", in: november.back(5))?.month == november.back(5))
        store.lists.inboxes = []
        #expect(store.monthPapers(of: "inb_harbor") == nil)
    }

    /// In the first half of a month the one before is due.
    @Test func itBeginsWithTheMonthWhoseBooksAreDone() async throws {
        let (store, _) = try await store(at: "2026-11-10T09:30:00Z") { _ in .json(PapersPage(items: [])) }
        let page = try #require(store.monthPapers(timeZone: .gmt))
        #expect(page.month == november.back(1) && page.months.first == november)
    }

    /// An answer that comes after another month was picked is of no use, nor is its failure.
    @Test(arguments: [true, false]) func anotherMonthLeavesTheLastBehind(fails: Bool) async throws {
        let gate = Gate()
        let old = [paper("msg_old", "2026-11-02T10:00:00Z")]
        let new = [paper("msg_new", "2026-10-02T10:00:00Z")]
        let (store, transport) = try await store { request in
            guard request.url!.query()!.contains("after=2026-11") else { return .json(PapersPage(items: new)) }
            await gate.wait()
            return fails ? .error("internal", "Broken.", status: 500) : .json(PapersPage(items: old))
        }
        let page = try #require(store.monthPapers(of: "inb_harbor", timeZone: .gmt))
        let first = Task { await page.load() }
        try await waitUntil("the first month is asked for") { transport.requests.count == 1 }
        page.month = november.back(1)
        await page.load()
        #expect(page.papers == new)
        await gate.open()
        await first.value
        #expect(page.papers == new && page.failure == nil)
    }

    @Test func anotherInboxOrMonthStartsAfresh() async throws {
        let one = paper("msg_a", "2026-11-02T10:00:00Z")
        let (store, _) = try await store { _ in .json(PapersPage(items: [one], missing: PapersMissing(unsorted: 1))) }
        let page = try #require(store.monthPapers(of: "inb_harbor", timeZone: .gmt))
        await page.load()
        try #require(page.papers != nil && page.missing != nil)
        page.month = november
        page.inboxId = "inb_harbor"
        #expect(page.papers != nil)
        page.month = november.back(1)
        #expect(page.papers == nil && page.missing == nil)
        await page.load()
        page.inboxId = "inb_personal"
        #expect(page.papers == nil && page.missing == nil)
    }

    @Test func whyTheyDidntComeIsSaidAndAskingAgainStartsOver() async throws {
        let refuses = Mutex(true)
        let one = paper("msg_a", "2026-11-02T10:00:00Z")
        let (store, _) = try await store { _ in
            refuses.withLock { $0 }
                ? .error("internal", "The server is busy.", status: 500) : .json(PapersPage(items: [one]))
        }
        let page = try #require(store.monthPapers(of: "inb_harbor", timeZone: .gmt))
        await page.load()
        #expect(page.papers == nil && page.failure == "The server is busy.")
        #expect(store.problem?.message == "The server is busy.")
        refuses.withLock { $0 = false }
        await page.load()
        #expect(page.papers == [one] && page.failure == nil)
    }

    /// A year of months, and as far back as the server holds mail of that inbox.
    @Test func theMonthsGoAsFarAsTheMailDoes() async throws {
        let since = Mutex("2026-10-20T00:00:00Z")
        let (store, _) = try await store { _ in
            .json(PapersPage(items: [], missing: PapersMissing(heldSince: time(since.withLock { $0 }))))
        }
        let page = try #require(store.monthPapers(of: "inb_harbor", timeZone: .gmt))
        let year = (0..<12).map(november.back)
        #expect(page.months == year)
        await page.load()
        #expect(page.months == year)
        since.withLock { $0 = "2024-09-20T00:00:00Z" }
        await page.load()
        #expect(page.months.first == november && page.months.last == Month(year: 2024, month: 9))
        #expect(page.months.count == 27)
        // Still there while another month is asked for, and not for another inbox.
        page.month = Month(year: 2024, month: 10)
        #expect(page.months.count == 27)
        page.inboxId = "inb_personal"
        #expect(page.months.last == Month(year: 2024, month: 10))
        page.month = november
        #expect(page.months == year)
    }

    @Test func onlyAServerThatHasThemIsAsked() async throws {
        let older = SampleServer()
        let store = try await filledStore(older)
        #expect(!store.hasPapers)
        let newer = SampleServer(bulk: true)
        let other = try await filledStore(newer)
        await other.loadServerInfo()
        #expect(other.hasPapers)
        let page = try #require(other.monthPapers(of: "inb_harbor", timeZone: .gmt))
        await page.load()
        #expect(page.papers?.map(\.threadId) == ["thr_6"])
        #expect(newer.asked(Self.route) == 1)
    }

    /// The sample has November's of each of its companies.
    @Test func theSampleHasPapers() async throws {
        let store = try await MailStore.sample()
        #expect(store.hasPapers)
        let page = try #require(store.monthPapers(of: "inb_personal", timeZone: .gmt))
        #expect(page.month == november)
        await page.load()
        #expect(page.papers?.map(\.threadId) == ["thr_10", "thr_18", "thr_17"])
        #expect(page.papers?.map { $0.files.map(\.filename) } == [["Tickets-7KQ2ZP.pdf"], [], []])
        #expect(page.papers?.last?.payment?.refund == true)
        #expect(page.missing?.heldSince != nil && page.missing?.screened == 0)
        page.month = november.back(3)
        await page.load()
        #expect(page.papers == [])
    }
}

/// The folder a month's papers go into.
struct PaperFolderTests {
    private let place = FileManager.default.temporaryDirectory.appending(
        path: "paper-folder-\(UUID().uuidString)", directoryHint: .isDirectory)

    private func names(_ folder: URL) throws -> [String] {
        try FileManager.default.contentsOfDirectory(atPath: folder.path(percentEncoded: false)).sorted()
    }

    @Test func eachNameAndEachContentIsThereOnce() async throws {
        defer { try? FileManager.default.removeItem(at: place) }
        let folder = try PaperFolder(named: "Harbor/Pine, November 2026", in: place)
        #expect(folder.url.lastPathComponent == "Harbor_Pine, November 2026")
        #expect(try await folder.add(Data("one".utf8), named: "Invoice.pdf") == "Invoice.pdf")
        #expect(try await folder.add(Data("two".utf8), named: "Invoice.pdf") == "Invoice 2.pdf")
        // Sent again with a reminder, under another name.
        #expect(try await folder.add(Data("one".utf8), named: "Reminder.pdf") == "Invoice.pdf")
        let kept = place.appending(path: "kept.pdf")
        try Data("three".utf8).write(to: kept)
        try FileManager.default.setAttributes([.posixPermissions: 0o444], ofItemAtPath: kept.path())
        #expect(try await folder.add(kept, named: "../Out.pdf") == "_Out.pdf")
        #expect(try names(folder.url) == ["Invoice 2.pdf", "Invoice.pdf", "_Out.pdf"])
        #expect(try String(contentsOf: folder.url.appending(path: "Invoice 2.pdf"), encoding: .utf8) == "two")
        // A copy the person may change.
        let copy = folder.url.appending(path: "_Out.pdf").path(percentEncoded: false)
        #expect(FileManager.default.isWritableFile(atPath: copy))
    }

    @Test func movedItTakesANumberWhereItsNameIsTaken() async throws {
        defer { try? FileManager.default.removeItem(at: place) }
        let downloads = place.appending(path: "Downloads", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: downloads, withIntermediateDirectories: true)
        var moved: [String] = []
        for number in 1...2 {
            let folder = try PaperFolder(
                named: "A.B, May 2026", in: place.appending(path: "\(number)", directoryHint: .isDirectory))
            _ = try await folder.add(Data("\(number)".utf8), named: "File.txt")
            moved.append(try await folder.move(to: downloads).lastPathComponent)
            #expect(!FileManager.default.fileExists(atPath: folder.url.path(percentEncoded: false)))
        }
        #expect(moved == ["A.B, May 2026", "A.B, May 2026 2"])
        #expect(try names(downloads) == moved)
        let second = downloads.appending(path: "A.B, May 2026 2/File.txt")
        #expect(try String(contentsOf: second, encoding: .utf8) == "2")
    }

    @Test func packedItIsOneFile() async throws {
        defer { try? FileManager.default.removeItem(at: place) }
        let folder = try PaperFolder(named: "Harbor, May 2026", in: place)
        _ = try await folder.add(Data("one".utf8), named: "File.txt")
        let packed = try await folder.pack()
        #expect(packed.lastPathComponent == "Harbor, May 2026.zip")
        // "PK", as every zip begins.
        #expect(try Data(contentsOf: packed).prefix(2) == Data("PK".utf8))
        #expect(try await folder.pack() == packed)
        #expect(try names(folder.url) == ["File.txt"])
    }
}
