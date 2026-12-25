import Foundation
import Testing

@testable import UsualMailKit

/// Files on a mail being written, and passing one on.
@MainActor
struct ComposeFileTests {
    private func pdf(_ name: String, _ bytes: Int = 3) -> NewFile {
        NewFile(name: name, data: Data(repeating: 7, count: bytes))
    }

    private func settled(_ model: ComposeModel) async throws {
        try await waitUntil("the files are there") { !model.isAddingFiles }
    }

    @Test func aFileGoesOntoTheDraftAtOnce() async throws {
        let server = SampleServer()
        let store = try await composingStore(server)
        let model = await composer(.reply(threadId: "thr_7"), store)
        model.add([pdf("Contact sheet.pdf"), pdf("notes.txt", 5)])
        #expect(model.files.map(\.name) == ["Contact sheet.pdf", "notes.txt"] && model.isAddingFiles)
        try await settled(model)
        #expect(model.files.map(\.state) == [.added, .added] && model.files.map(\.size) == [3, 5])
        #expect(model.files.map(\.mimeType) == ["application/pdf", "text/plain"])
        // Saved once first, so there is a draft to put them on.
        let id = try #require(model.draftId)
        #expect(
            server.draftRequests == [
                "POST /v1/drafts", "POST /v1/drafts/\(id)/files?name=Contact%20sheet.pdf",
                "POST /v1/drafts/\(id)/files?name=notes.txt",
            ])
        // A file is worth keeping without a word.
        #expect(await model.close())
        #expect(server.draft(id)?.files?.count == 2)
    }

    @Test func aFileThatDoesntFitNeverGoesUp() async throws {
        let server = SampleServer()
        server.state.withLock { $0.maxFilesBytes = 1_000_000 }
        let model = await composer(.reply(threadId: "thr_7"), try await composingStore(server))
        model.add([pdf("Film.mov", 1_200_000)])
        #expect(model.problem == "“Film.mov” is 1.2 MB. A mail carries at most 1 MB of files.")
        #expect(model.files.isEmpty && server.draftRequests.isEmpty)
        model.add([pdf("One.pdf", 700_000), pdf("Two.pdf", 700_000)])
        #expect(model.problem == "“Two.pdf” doesn't fit: a mail carries at most 1 MB of files together.")
        try await settled(model)
        #expect(model.files.map(\.name) == ["One.pdf"])
    }

    @Test func aFileTheServerRefusesSaysWhyAndHoldsTheSend() async throws {
        let server = SampleServer()
        let model = await composer(.reply(threadId: "thr_7"), try await composingStore(server))
        model.body = "Here it is"
        await model.save()
        let id = try #require(model.draftId)
        server.failOnce(
            "POST /v1/drafts/\(id)/files", with: .error("invalid", "The files are too large together", status: 400))
        model.add([pdf("One.pdf")])
        try await settled(model)
        #expect(model.files.first?.state == .failed("The files are too large together"))
        #expect(await !model.send())
        #expect(model.problem == "“One.pdf” isn't on the mail yet. Take it off, or add it again.")
        await model.remove(model.files[0])
        #expect(model.files.isEmpty)
        #expect(await model.send())
    }

    @Test func aFileCanBeTakenOff() async throws {
        let server = SampleServer()
        let model = await composer(.draft("drf_1"), try await composingStore(server))
        model.add([pdf("One.pdf"), pdf("Two.pdf")])
        try await settled(model)
        await model.remove(model.files[0])
        #expect(model.files.map(\.name) == ["Two.pdf"] && server.draft("drf_1")?.files?.map(\.filename) == ["Two.pdf"])
        // A refusal puts it back.
        let file = model.files[0]
        server.failOnce(
            "DELETE /v1/drafts/drf_1/files/\(file.id)",
            with: .error("internal", "The server had a problem", status: 500))
        await model.remove(file)
        #expect(model.files.map(\.name) == ["Two.pdf"] && model.problem == "The server had a problem")
    }

    @Test func sendingWaitsForTheFiles() async throws {
        let server = SampleServer()
        let model = await composer(.reply(threadId: "thr_7"), try await composingStore(server))
        model.body = "Here it is"
        model.add([pdf("One.pdf")])
        #expect(await model.send())
        let id = try #require(server.data.drafts.last?.id)
        #expect(
            server.draftRequests.suffix(2) == [
                "POST /v1/drafts/\(id)/files?name=One.pdf", "POST /v1/drafts/\(id)/send",
            ])
        #expect(server.draft(id)?.files?.map(\.filename) == ["One.pdf"])
    }

    @Test func aForwardBringsItsFilesAndOneCanStayBehind() async throws {
        let server = SampleServer()
        let store = try await composingStore(server)
        let model = await composer(.forward(threadId: "thr_7", messageId: "msg_7b"), store)
        #expect(model.kind == .forward && model.subject == "Fwd: Re: Photos from the harbour shoot" && model.to.isEmpty)
        #expect(model.files.map(\.name) == ["harbour-contact-sheet.pdf"] && model.files[0].forwarded)
        let id = try #require(model.draftId)
        #expect(server.draft(id)?.forwardOf == "msg_7b" && server.draft(id)?.threadId == nil)
        await model.remove(model.files[0])
        #expect(model.files.isEmpty)
        // Nobody wrote anything: the draft goes as it is closed.
        #expect(await model.close())
        await model.clearing?.value
        #expect(server.draft(id) == nil)
    }

    @Test func aForwardGoesOutWithoutAWord() async throws {
        let server = SampleServer()
        let model = await composer(.forward(threadId: "thr_1", messageId: "msg_1b"), try await composingStore(server))
        #expect(model.draftId == nil)  // no files to show, so nothing is saved yet
        model.typed[.to] = "priya@lumen.example"
        #expect(model.canSend)
        #expect(await model.send())
        let sent = try #require(server.data.drafts.last)
        #expect(sent.forwardOf == "msg_1b" && sent.to.map(\.email) == ["priya@lumen.example"] && sent.state == .queued)
    }

    @Test func filesOnThisDeviceAreReadWhenTheyGoUp() async throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "compose-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let url = folder.appending(path: "Plan.pdf")
        try Data("plan".utf8).write(to: url)
        let file = try NewFile(at: url)
        #expect(file.name == "Plan.pdf" && file.mimeType == "application/pdf" && file.size == 4)
        #expect(try file.read() == Data("plan".utf8))
        #expect(throws: NewFile.Refused.folder(folder.lastPathComponent)) { try NewFile(at: folder) }
        #expect(throws: NewFile.Refused.unreadable("Gone.pdf")) { try NewFile(at: folder.appending(path: "Gone.pdf")) }
        #expect(NewFile(name: "odd.zzz9", data: Data()).mimeType == "application/octet-stream")
        // One deleted between picking it and its turn says so on its chip.
        let model = await composer(.reply(threadId: "thr_7"), try await composingStore(SampleServer()))
        try FileManager.default.removeItem(at: url)
        model.add([file])
        try await settled(model)
        #expect(model.files.first?.state == .failed("“Plan.pdf” couldn't be read."))
    }
}
