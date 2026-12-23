import Foundation
import Testing
import UniformTypeIdentifiers

@testable import UsualMailKit
@testable import UsualMailUI

/// Which files of mail are shown, and in which words.
@MainActor
struct MailFileListTests {
    private func file(
        _ name: String, id: String, inline: Bool = false, type: String = "application/pdf", size: Int = 10
    )
        -> AttachmentMeta
    {
        AttachmentMeta(id: id, filename: name, mimeType: type, size: size, inline: inline)
    }

    private func mail(_ id: String, _ files: [AttachmentMeta], html: String? = nil) -> Message {
        var mail = SampleData.bundled.messages[0]
        mail.id = id
        mail.attachments = files
        mail.html = html
        return mail
    }

    @Test func aMailsFilesAreWhatAPersonWouldOpen() {
        let message = mail(
            "m1",
            [
                file("Contract.pdf", id: "a"),
                file("logo.png", id: "b", inline: true, type: "image/png"),
                file("photo.jpg", id: "c", inline: true, type: "image/jpeg"),
                file("smime.p7s", id: "d", type: "application/pkcs7-signature"),
            ], html: "<p>Hi</p><img src=\"cid:logo.png@x\">")
        // The logo is in the mail, the photo isn't, and the signature is nothing to open.
        #expect(MailFileList.files(of: message).map(\.name) == ["Contract.pdf", "photo.jpg"])
        #expect(MailFileList.files(of: mail("m2", [])).isEmpty)
    }

    @Test func aConversationsFilesAreInOneListTheNewestFirstAndOnce() {
        let logo = file("logo.gif", id: "l", type: "image/gif", size: 5)
        let messages = [
            mail("m1", [file("Terms.pdf", id: "a", size: 1), logo]),
            mail("m2", [file("Terms.pdf", id: "a", size: 2), logo]),
            mail("m3", []),
        ]
        let files = MailFileList.conversation(messages)
        // The second Terms is another file; the logo is the same one.
        #expect(files.map(\.id) == ["m2/a", "m2/l", "m1/a"])
        #expect(FileWords.count(files.count) == "3 files in this conversation")
        #expect(FileWords.count(1) == "1 file in this conversation")
    }

    @Test func theNewestMailsOwnFilesNeedNoList() {
        let own = [mail("m1", []), mail("m2", [file("Terms.pdf", id: "a")])]
        #expect(MailFileList.conversation(own).isEmpty)
        #expect(MailFileList.conversation([own[1]]).isEmpty && MailFileList.conversation([]).isEmpty)
    }

    @Test func aFileSaysWhoseItIsAndSinceWhen() throws {
        var message = mail("m1", [file("Terms.pdf", id: "a")])
        message.from = Address(name: "Dana Whitfield", email: "dana@lumen.example")
        message.date = Date(timeIntervalSince1970: 1_794_787_200)  // 2026-11-16 00:00 UTC
        message.outgoing = false
        let (zone, english) = (try #require(TimeZone(identifier: "UTC")), Locale(identifier: "en_GB"))
        #expect(
            FileWords.source(MailFile(message.attachments[0], in: message), timeZone: zone, locale: english)
                == "Dana Whitfield, 16 Nov 2026")
        message.outgoing = true
        #expect(
            FileWords.source(MailFile(message.attachments[0], in: message), timeZone: zone, locale: english)
                == "You, 16 Nov 2026")
    }

    private func files(_ folder: URL) -> MailFiles {
        MailFiles(directory: folder) { AttachmentData(data: Data($0.name.utf8), mimeType: $0.meta.mimeType) }
    }

    @Test func aDragCarriesTheFileOnceItIsHereAndItsPromiseBefore() async throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "mail-drag-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }
        let files = files(folder)
        // A sender's program that doesn't know a type: the name's ending does.
        let terms = MailFile(file("Terms.pdf", id: "a", type: "application/octet-stream"), in: mail("m1", []))
        let promised = FileDrag.item(terms, from: files)
        #expect(promised.registeredTypeIdentifiers == [UTType.pdf.identifier])
        #expect(promised.suggestedName == "Terms.pdf")
        let fetched: Data = try await withCheckedThrowingContinuation { done in
            _ = promised.loadFileRepresentation(forTypeIdentifier: UTType.pdf.identifier) { url, error in
                done.resume(
                    with: Result { try Data(contentsOf: url ?? { throw error ?? CocoaError(.fileNoSuchFile) }()) })
            }
        }
        #expect(String(decoding: fetched, as: UTF8.self) == "Terms.pdf")
        let here = FileDrag.item(terms, from: files)
        #expect(here.registeredTypeIdentifiers.contains(UTType.fileURL.identifier))
        #expect(here.suggestedName == "Terms.pdf")
    }

    @Test func savingPutsFilesInTheFolderAndKnowsWhere() async throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "mail-save-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }
        let files = files(folder.appending(path: "kept"))
        let downloads = folder.appending(path: "Downloads")
        let message = mail("m1", [file("One.pdf", id: "a"), file("Two.pdf", id: "b")])
        let list = MailFileList.files(of: message)
        let desk = FileDesk()
        await desk.save(list, from: files, in: downloads)
        #expect(list.map { desk.saved[$0.id]?.lastPathComponent } == ["One.pdf", "Two.pdf"])
        #expect(try FileManager.default.contentsOfDirectory(atPath: downloads.path).sorted() == ["One.pdf", "Two.pdf"])
    }

    @Test func aWebPageIsKnownWhateverItIsCalled() {
        let page = Data("<!DOCTYPE html><html><body><img src=\"https://track.example/1.gif\">".utf8)
        for name in ["voicemail.html", "PAGE.HTM", "x.xhtml", "logo.svg", "saved.webarchive"] {
            #expect(WebPage.isOne(named: name, head: Data()), "\(name)")
        }
        for name in ["Offer.doc", "Prices.xls", "noending", "odd.bin", "scan.pdf"] {
            #expect(WebPage.isOne(named: name, head: page), "\(name)")
        }
        #expect(
            WebPage.isOne(named: "Offer.doc", head: "\u{FEFF}  <HTML xmlns:o=\"x\">".data(using: .utf16LittleEndian)!))
        #expect(
            WebPage.isOne(named: "Offer.doc", head: Data("MIME-Version: 1.0\r\nContent-Type: multipart/related".utf8)))
        // Text is shown as text, and real documents are what they say.
        #expect(!WebPage.isOne(named: "notes.txt", head: page) && !WebPage.isOne(named: "list.csv", head: page))
        #expect(!WebPage.isOne(named: "Offer.doc", head: Data([0xD0, 0xCF, 0x11, 0xE0, 0xA1, 0xB1, 0x1A, 0xE1])))
        #expect(!WebPage.isOne(named: "Contract.pdf", head: Data("%PDF-1.7\n%\u{E2}".utf8)))
        #expect(!WebPage.isOne(named: "mail.eml", head: Data("From: a@b.example\r\nMIME-Version: 1.0".utf8)))
    }

    @Test func aWebPageIsSaidAndNotPreviewed() async throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "mail-page-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }
        let files = MailFiles(directory: folder) { _ in
            AttachmentData(data: Data("<html><body>Sign in</body></html>".utf8), mimeType: "application/msword")
        }
        let list = MailFileList.files(of: mail("m1", [file("Invoice.doc", id: "a", type: "application/msword")]))
        let desk = FileDesk()
        await desk.preview(list[0], from: files)
        #expect(desk.shown == nil && desk.webPages == [list[0].id])
    }

    @Test func thePressBeforeDoesntOpenOverTheLast() async throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "mail-press-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }
        let files = MailFiles(directory: folder) { file in
            // The first one pressed is the slow one.
            if file.name == "Slow.pdf" { try await Task.sleep(for: .milliseconds(150)) }
            return AttachmentData(data: Data(), mimeType: "application/pdf")
        }
        let list = MailFileList.files(of: mail("m1", [file("Slow.pdf", id: "a"), file("Quick.pdf", id: "b")]))
        let desk = FileDesk()
        let slow = Task { await desk.preview(list[0], from: files) }
        await Task.yield()
        await desk.preview(list[1], from: files)
        #expect(desk.shown?.lastPathComponent == "Quick.pdf")
        await slow.value
        #expect(desk.shown?.lastPathComponent == "Quick.pdf")
    }
}
