import Foundation
import Testing

@testable import UsualMailKit
@testable import UsualMailUI

/// What is asked before words are lost: as a draft is deleted, and as the Mac app quits with a mail that isn't on the
/// server.
@MainActor
struct LeavingMailTests {
    @Test func deletingADraftSaysWhatGoesWithIt() throws {
        var draft = try #require(SampleData.bundled.drafts.first)
        draft.state = .draft
        draft.files = nil
        #expect(DeleteDraft.words(draft) == "Its words are gone for good.")
        draft.files = [DraftFile(id: "dfl_1", filename: "offer.pdf", mimeType: "application/pdf", size: 10)]
        #expect(DeleteDraft.words(draft) == "Its words and files are gone for good.")
        draft.state = .queued
        #expect(DeleteDraft.words(draft) == "It doesn't go out then. Its words and files are gone for good.")
    }

    #if os(macOS)
        private func writing(_ server: ComposeServer) async throws -> (MailStore, ComposeModel) {
            let store = try await server.store()
            let model = ComposeModel(.new(inboxId: "inb_harbor"), store: store)
            model.saveDelay = .seconds(3600)
            await model.open()
            model.body = "Half a thought"
            return (store, model)
        }

        @Test func quittingWaitsUntilWhatIsWrittenIsSaved() async throws {
            let server = ComposeServer()
            let (store, model) = try await writing(server)
            #expect(store.unsavedMail == .words)
            #expect(await MacDelegate.save(store, patience: .seconds(600)))
            #expect(store.unsavedMail == nil && server.drafts.map(\.body) == ["Half a thought"])
            _ = model
        }

        /// The request itself may wait a minute.
        @Test(.timeLimit(.minutes(1))) func aServerThatDoesntAnswerDoesntKeepTheAppFromQuitting() async throws {
            let server = ComposeServer()
            let (store, model) = try await writing(server)
            server.silent(true)
            #expect(await !MacDelegate.save(store, patience: .milliseconds(100)))
            #expect(store.unsavedMail == .words && model.saved == .saving)
            // Kept writing instead, it is saved once the server answers.
            server.silent(false)
            try await waitUntil("it is saved") { model.saved == .saved }
        }

        @Test func whatTheQuestionSaysFitsWhatIsMissing() {
            #expect(MacDelegate.words(.unsent).title == "A mail hasn't gone out yet")
            #expect(MacDelegate.words(.words).title == "A mail you are writing isn't saved")
            #expect(MacDelegate.words(.files).title == "A file isn't on your mail yet")
            #expect(MacDelegate.words(nil).title == "A mail didn't go out")
        }
    #endif
}
