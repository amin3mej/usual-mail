import Foundation
import Testing

@testable import UsualMailKit
@testable import UsualMailUI

/// A month's receipts and invoices on their way into one folder (`PapersSaving`).
@MainActor
struct PapersSavingTests {
    private let name = PapersBench.name
    private let invoice = Paper.made("msg_1", files: ["Invoice.pdf"])
    private let terms = Paper.made("msg_2", on: "2026-11-16T10:00:00Z", files: ["Broken.pdf", "Terms.pdf"])

    @Test func allOfItGoesIntoOneFolder() async throws {
        let bench = try PapersBench()
        let saving = bench.saving()
        saving.save([.refund(), invoice], named: name, .downloads)
        #expect(saving.phase == .fetching(0, of: 2))
        await saving.finished()
        let place = bench.place
        #expect(saving.phase == .saved(place))
        let files = [
            "2026-11-14 Lumen Outdoor, Your refund for order 5512.pdf", "2026-11-15 Kestrel Roasters, Invoice.pdf",
        ]
        #expect(bench.saved == [name: files + ["\(name).csv"]])
        // What came is in it, and the list says which line's file is which.
        #expect(try String(contentsOf: place.appending(path: files[0]), encoding: .utf8) == "msg_refund")
        #expect(try String(contentsOf: place.appending(path: files[1]), encoding: .utf8) == "Invoice.pdf")
        let list = try PapersBench.list(in: place)
        #expect(list.count == 2 && zip(list, files).allSatisfy { $0.contains($1) }, "\(list)")
        // Once more, beside the first.
        saving.save([invoice], named: name, .downloads)
        await saving.finished()
        #expect(bench.saved["\(name) 2"] == [files[1], "\(name).csv"])
        #expect(bench.asked.sorted() == ["Invoice.pdf", "msg_refund"], "each is fetched once")
    }

    @Test func aFewAreFetchedAtATimeAndItSaysHowManyAreHere() async throws {
        let bench = try PapersBench()
        bench.holds = true
        let saving = bench.saving()
        saving.save((1...7).map { .made("msg_\($0)", files: ["\($0).pdf"]) }, named: name, .downloads)
        try await waitUntil("the first are asked for") { bench.asked.count == 3 }
        try await pause(.milliseconds(100))
        #expect(bench.asked.count == 3 && saving.phase == .fetching(0, of: 7))
        bench.giveOne()
        try await waitUntil("the next is asked for") { bench.asked.count == 4 }
        #expect(saving.phase == .fetching(1, of: 7) && saving.step == .fetching(0, of: 7))
        bench.giveAll()
        await saving.finished()
        #expect(bench.most == 3 && bench.asked.count == 7)
        #expect(bench.saved[name]?.count == 8)
    }

    @Test func nothingLeavesWhileSomethingIsMissing() async throws {
        let bench = try PapersBench()
        bench.refused = ["Broken.pdf": "The mailbox closed the connection.", "msg_refund": "It's too long."]
        let saving = bench.saving()
        saving.save([.refund(), invoice, terms], named: name, .downloads)
        await saving.finished()
        let missed = [
            PapersSaving.Missed(name: "the mail from Lumen Outdoor", why: "It's too long."),
            .init(name: "“Broken.pdf”", why: "The mailbox closed the connection."),
        ]
        #expect(saving.phase == .short(missed) && bench.saved.isEmpty)
        // Asked again, only for what isn't here; a mail is printed once.
        (bench.asked, bench.refused["msg_refund"]) = ([], nil)
        saving.tryAgain()
        #expect(saving.phase == .fetching(2, of: 4))
        await saving.finished()
        #expect(bench.asked.sorted() == ["Broken.pdf", "msg_refund"])
        #expect(saving.phase == .short([missed[1]]) && bench.saved.isEmpty)
        (bench.asked, bench.refused) = ([], [:])
        saving.tryAgain()
        await saving.finished()
        #expect(bench.asked == ["Broken.pdf"] && bench.saved[name]?.count == 5)
    }

    @Test func savedWithoutSomethingTheListSaysSo() async throws {
        let bench = try PapersBench()
        bench.refused = ["Broken.pdf": "No.", "msg_refund": "No."]
        let saving = bench.saving()
        saving.save([.refund(), terms], named: name, .downloads)
        await saving.finished()
        bench.asked = []
        saving.saveWithoutThem()
        await saving.finished()
        #expect(bench.asked.isEmpty)
        #expect(bench.saved == [name: ["2026-11-16 Kestrel Roasters, Terms.pdf", "\(name).csv"]])
        let list = try PapersBench.list(in: bench.downloads.appending(path: name))
        #expect(list[0].contains(",The mail (not saved),"), "\(list)")
        #expect(list[1].contains("Broken.pdf (not saved); 2026-11-16 Kestrel Roasters, Terms.pdf"), "\(list)")
    }

    /// An invoice that came again with its reminder, twice even, is one file, which both lines name.
    @Test func whatCameTwiceIsThereOnce() async throws {
        let bench = try PapersBench()
        let saving = bench.saving()
        var reminder = Paper.made("msg_9", on: "2026-11-28T10:00:00Z", files: ["Invoice.pdf"])
        reminder.files.append(reminder.files[0])
        reminder.files[1].id = "again"
        saving.save([invoice, reminder], named: name, .downloads)
        await saving.finished()
        let file = "2026-11-15 Kestrel Roasters, Invoice.pdf"
        #expect(bench.saved == [name: [file, "\(name).csv"]])
        let list = try PapersBench.list(in: bench.downloads.appending(path: name))
        #expect(list.map { $0.components(separatedBy: file).count } == [2, 2], "\(list)")
    }

    @Test func calledOffItStopsAndNothingIsSaved() async throws {
        let bench = try PapersBench()
        bench.holds = true
        let saving = bench.saving()
        saving.save((1...6).map { .made("msg_\($0)", files: ["\($0).pdf"]) }, named: name, .downloads)
        try await waitUntil("the first are asked for") { bench.asked.count == 3 }
        saving.callOff()
        #expect(saving.phase == .ready)
        bench.giveAll()
        try await pause(.milliseconds(200))
        #expect(bench.asked.count == 3 && saving.phase == .ready && bench.saved.isEmpty)
    }

    /// The iPhone: the system asks where in Files, and says how that went.
    @Test func inFilesThePersonChoosesWhere() async throws {
        let bench = try PapersBench()
        let saving = bench.saving()
        saving.save([invoice], named: name, .files)
        await saving.finished()
        let folder = try #require(saving.moving)
        #expect(folder.lastPathComponent == name && PapersBench.names(in: folder).count == 2)
        #expect(saving.phase == .ready && bench.saved.isEmpty)
        // Left without choosing.
        saving.moved(nil)
        #expect(saving.phase == .ready && saving.moving == nil)
        saving.moved(.failure(CocoaError(.fileWriteOutOfSpace)))
        guard case .refused(let words) = saving.phase else { Issue.record("\(saving.phase)"); return }
        #expect(words.hasPrefix("The folder couldn't be saved. "))
        saving.moved(.success(folder))
        #expect(saving.phase == .saved(nil))
    }

    @Test func theShareSheetTakesItAsOneFile() async throws {
        let bench = try PapersBench()
        let saving = bench.saving()
        saving.save([invoice], named: name, .share)
        await saving.finished()
        let packed = try #require(saving.shared)
        #expect(packed.lastPathComponent == "\(name).zip" && saving.phase == .ready)
        #expect(try Data(contentsOf: packed).prefix(2) == Data("PK".utf8))
        saving.callOff()
        #expect(saving.shared == nil)
    }

    @Test func aFolderThatCantGoThereSaysWhy() async throws {
        let bench = try PapersBench()
        // A file in the way of the folder it goes to.
        try FileManager.default.removeItem(at: bench.downloads)
        try Data().write(to: bench.downloads)
        let saving = bench.saving()
        saving.save([invoice], named: name, .downloads)
        await saving.finished()
        guard case .refused(let words) = saving.phase else { Issue.record("\(saving.phase)"); return }
        #expect(words.hasPrefix("The folder couldn't be saved. "))
        try FileManager.default.removeItem(at: bench.downloads)
        try FileManager.default.createDirectory(at: bench.downloads, withIntermediateDirectories: true)
        saving.save([invoice], named: name, .downloads)
        await saving.finished()
        #expect(bench.saved[name]?.count == 2)
    }

    /// The app forgot its files meanwhile, those that had come with them.
    @Test func whatIsGoneIsFetchedAgain() async throws {
        let bench = try PapersBench()
        bench.refused = ["Broken.pdf": "No."]
        let saving = bench.saving()
        saving.save([invoice, terms], named: name, .downloads)
        await saving.finished()
        bench.files.clear()
        saving.saveWithoutThem()
        await saving.finished()
        guard case .refused = saving.phase else { Issue.record("\(saving.phase)"); return }
        #expect(bench.saved.isEmpty)
        (bench.asked, bench.refused) = ([], [:])
        saving.save([invoice, terms], named: name, .downloads)
        await saving.finished()
        #expect(bench.asked.sorted() == ["Broken.pdf", "Invoice.pdf", "Terms.pdf"])
        #expect(bench.saved[name]?.count == 4)
    }

    @Test func aVisitorIsToldThatThereIsNoServer() async throws {
        let saving = PapersSaving(try await MailStore.sample())
        saving.save([invoice], named: name, .downloads)
        #expect(saving.phase == .refused(Onboarding.Sample.noServer))
    }
}
