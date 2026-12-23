import Foundation
import Testing

@testable import UsualMailKit

/// The files of mail on this device.
@MainActor
struct MailFileTests {
    /// Counts what is asked of the server, and holds or refuses it.
    @MainActor private final class Asked {
        private(set) var names: [String] = []
        var error: (any Error)?
        private var held: CheckedContinuation<Void, Never>?
        private var holding = false

        func hold() { holding = true }
        func refuse(_ error: (any Error)?) { self.error = error }
        func letGo() {
            holding = false
            held?.resume()
            held = nil
        }

        func answer(_ file: MailFile) async throws -> AttachmentData {
            names.append(file.name)
            if holding { await withCheckedContinuation { held = $0 } }
            if let error { throw error }
            return AttachmentData(data: Data("bytes of \(file.id)".utf8), mimeType: file.meta.mimeType)
        }
    }

    private let folder = FileManager.default.temporaryDirectory.appending(
        path: "mail-files-\(UUID().uuidString)", directoryHint: .isDirectory)

    private func files(_ asked: Asked) -> MailFiles {
        MailFiles(directory: folder) { try await asked.answer($0) }
    }

    private func file(_ name: String, id: String = "att_1", message: String = "msg_1", type: String = "application/pdf")
        -> MailFile
    {
        var mail = SampleData.bundled.messages[0]
        mail.id = message
        return MailFile(AttachmentMeta(id: id, filename: name, mimeType: type, size: 3, inline: false), in: mail)
    }

    private func text(_ url: URL?) throws -> String {
        try String(contentsOf: #require(url), encoding: .utf8)
    }

    private func mode(_ url: URL) throws -> Int {
        let attributes = try FileManager.default.attributesOfItem(atPath: url.path(percentEncoded: false))
        return try #require(attributes[.posixPermissions] as? Int)
    }

    @Test func aFileIsFetchedOnceAndCantBeWrittenTo() async throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        let asked = Asked()
        let files = files(asked)
        let contract = file("Contract.pdf")
        #expect(files.url(of: contract) == nil)
        // Two at once ask once.
        async let one = files.fetch(contract)
        async let two = files.fetch(contract)
        let (first, second) = await (one, two)
        #expect(first == second && first?.lastPathComponent == "Contract.pdf")
        #expect(try text(first) == "bytes of msg_1/att_1")
        #expect(try mode(#require(first)) == 0o444)
        #expect(files.states.isEmpty && files.url(of: contract) == first)
        await files.fetch(contract)
        #expect(asked.names == ["Contract.pdf"])
    }

    @Test func twoFilesOfOneNameAreTwoFiles() async throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        let files = files(Asked())
        let one = await files.fetch(file("image001.png", id: "att_1"))
        let two = await files.fetch(file("image001.png", id: "att_2"))
        let other = await files.fetch(file("image001.png", id: "att_1", message: "msg_2"))
        #expect(try text(one) == "bytes of msg_1/att_1" && text(two) == "bytes of msg_1/att_2")
        #expect(try text(other) == "bytes of msg_2/att_1")
    }

    @Test func oneSomeoneWaitsForSaysSoAndOneAskedAheadDoesnt() async throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        let asked = Asked()
        asked.hold()
        let files = files(asked)
        let contract = file("Contract.pdf")
        let ahead = Task { await files.fetch(contract, quietly: true) }
        try await waitUntil("it is asked for") { asked.names.count == 1 }
        #expect(files.states.isEmpty)
        // Pressed meanwhile: the same request, now with someone waiting.
        let pressed = Task { await files.fetch(contract) }
        try await waitUntil("it says so") { files.states[contract.id] == .fetching }
        asked.letGo()
        let (first, second) = await (ahead.value, pressed.value)
        #expect(first != nil && first == second && files.states.isEmpty)
        #expect(asked.names.count == 1)
    }

    @Test func aRefusalIsSaidAndAskingAgainAsksAgain() async throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        let asked = Asked()
        asked.refuse(APIError.server(code: .providerError, message: "Gmail didn't answer", status: 502))
        let files = files(asked)
        let contract = file("Contract.pdf")
        #expect(await files.fetch(contract, quietly: true) == nil && files.states.isEmpty)
        #expect(await files.fetch(contract) == nil)
        #expect(files.states == [contract.id: .failed("Gmail didn't answer")])
        asked.refuse(nil)
        #expect(await files.fetch(contract) != nil && files.states.isEmpty)
        #expect(asked.names.count == 3)
    }

    @Test func aSavedCopyIsThePersonsToChange() async throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        let files = files(Asked())
        let downloads = folder.appending(path: "Downloads", directoryHint: .isDirectory)
        let contract = file("Contract.v2.pdf")
        let first = try #require(await files.save(contract, in: downloads))
        let second = try #require(await files.save(contract, in: downloads))
        let third = try #require(await files.save(contract, in: downloads))
        #expect(
            [first, second, third].map(\.lastPathComponent) == [
                "Contract.v2.pdf", "Contract.v2 2.pdf", "Contract.v2 3.pdf",
            ])
        #expect(try mode(second) == 0o644 && text(third) == "bytes of msg_1/att_1")
        // Over a file the person chose.
        let chosen = downloads.appending(path: "Old.pdf")
        try Data("something much longer than what replaces it".utf8).write(to: chosen)
        #expect(await files.save(contract, at: chosen))
        #expect(try text(chosen) == "bytes of msg_1/att_1")
        // One for another app is in a folder of its own.
        let copies = (await files.copy(contract), await files.copy(contract))
        #expect(copies.0 != copies.1 && copies.0?.lastPathComponent == "Contract.v2.pdf")
    }

    @Test func aFolderThatCantBeWrittenIsSaid() async throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        let files = files(Asked())
        let contract = file("Contract.pdf")
        #expect(await files.save(contract, in: URL(filePath: "/dev/null/nowhere")) == nil)
        guard case .failed(let words) = files.states[contract.id] else {
            Issue.record("nothing said")
            return
        }
        #expect(words.hasPrefix("“Contract.pdf” couldn't be saved: "))
    }

    @Test func forgettingTakesTheFilesAndThoseOnTheirWay() async throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        let asked = Asked()
        let files = files(asked)
        let (kept, late) = (file("Kept.pdf"), file("Late.pdf", id: "att_2"))
        let url = try #require(await files.fetch(kept))
        asked.hold()
        let waiting = Task { await files.fetch(late) }
        try await waitUntil("it is on its way") { asked.names.count == 2 }
        files.clear()
        #expect(files.states.isEmpty && !FileManager.default.fileExists(atPath: url.path(percentEncoded: false)))
        asked.letGo()
        #expect(await waiting.value == nil && files.states.isEmpty && files.url(of: late) == nil)
    }

    @Test func namesStayInsideTheirFolderAndSayWhatTheyAre() {
        #expect(MailFile.safeName("../../etc/passwd", fallback: "x") == "_.._etc_passwd")
        #expect(MailFile.safeName("...", fallback: "Attachment") == "Attachment")
        #expect(MailFile.safeName("a:b\\c.pdf", fallback: "x") == "a_b_c.pdf")
        #expect(MailFile.safeName("two\r\nlines.txt", fallback: "x") == "two__lines.txt")
        // Turned round, this reads "invoiceexe.pdf".
        #expect(MailFile.safeName("invoice\u{202E}fdp.exe", fallback: "x") == "invoicefdp.exe")
        let long = MailFile.safeName(String(repeating: "é", count: 300) + ".pdf", fallback: "x")
        #expect(long.hasSuffix("é.pdf") && long.utf8.count <= 200)
        #expect(
            file("", type: "image/png").name == "Attachment.png" && file(" ", type: "nonsense").name == "Attachment")
        #expect(file("Übersicht 2026.pdf").name == "Übersicht 2026.pdf")
    }

    @Test func aSignatureIsNoFile() {
        #expect(MailFile.isSignature(file("smime.p7s", type: "application/PKCS7-signature").meta))
        #expect(!MailFile.isSignature(file("Contract.pdf").meta))
    }
}

/// Through a store and its server.
@MainActor
struct StoreFileTests {
    private func mail(_ id: String) throws -> MailFile {
        let message = try #require(SampleData.bundled.messages.first { $0.id == id })
        return MailFile(message.attachments[0], in: message)
    }

    @Test func theServerIsAskedForIt() async throws {
        let server = SampleServer()
        // Not the app's own folder: signing in and out, tested beside this, empties it.
        let folder = FileManager.default.temporaryDirectory.appending(path: "mail-files-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }
        let store = MailStore(
            client: server.client(), local: try await LocalStore.sample(),
            files: MailFiles(client: server.client(), directory: folder))
        let file = try mail("msg_6a")
        let url = try #require(await store.files.fetch(file))
        #expect(url.path.hasPrefix(folder.path))
        #expect(try String(contentsOf: url, encoding: .utf8) == "bytes of Invoice-2026-118.pdf")
        #expect(server.requests.last?.pathAndQuery == "/v1/messages/msg_6a/attachments/att_6")
    }

    @Test func aSampleHasNoFilesToFetch() async throws {
        let store = try await MailStore.sample(.bundled)
        let file = try mail("msg_7b")
        #expect(await store.files.fetch(file) == nil)
        #expect(store.files.states[file.id] == .failed(Onboarding.Sample.noServer))
    }
}
