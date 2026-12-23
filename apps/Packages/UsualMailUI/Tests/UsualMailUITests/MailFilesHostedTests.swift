import AppKit
import SwiftUI
import Testing

@testable import UsualMailKit
@testable import UsualMailUI

/// A mail's files laid out as SwiftUI does it.
@MainActor
struct MailFilesHostedTests {
    private func height(_ view: some View, width: CGFloat = 330) -> CGFloat {
        let host = NSHostingView(rootView: view.frame(width: width).fixedSize(horizontal: false, vertical: true))
        host.layoutSubtreeIfNeeded()
        return host.fittingSize.height
    }

    @Test func somethingInAFlowIsAsTallAsItsWordsTake() {
        let words = Text(verbatim: "Harbor & Pine is paused, so your server can't fetch this file from its mailbox.")
            .font(.system(size: 11)).fixedSize(horizontal: false, vertical: true).frame(maxWidth: 200)
        let alone = height(words, width: 200)
        #expect(alone > 25)
        #expect(height(FlowLayout { words }) == alone)
        // Beside something short, and on a line of its own.
        #expect(
            height(
                FlowLayout {
                    words; Text(verbatim: "x")
                }) == alone)
    }

    @Test func aFileThatDidntComeSaysWhyInARoomOfItsOwn() async throws {
        let store = try await MailStore.sample(.bundled)
        let message = try #require(SampleData.bundled.messages.first { $0.id == "msg_6a" })
        let files = MailFileList.files(of: message)
        let view = MessageFiles(files: files).environment(store)
        let before = height(view, width: 200)
        #expect(before >= FileSize.chip)
        await store.files.fetch(files[0])
        #expect(store.files.states[files[0].id] == .failed(Onboarding.Sample.noServer))
        // Two lines of small words more, and the padding around both.
        #expect(height(view, width: 200) >= before + 24)
    }

    @Test func aMailWithoutFilesTakesNoRoom() async throws {
        let store = try await MailStore.sample(.bundled)
        #expect(height(MessageFiles(files: []).environment(store)) == 0)
    }

    @Test func theConversationsListOpensToARowAFile() async throws {
        let store = try await MailStore.sample(.bundled)
        let mail = SampleData.bundled.messages[0]
        let files = ["One.pdf", "Two.pdf", "Three.pdf"].map {
            MailFile(
                AttachmentMeta(id: $0, filename: $0, mimeType: "application/pdf", size: 9, inline: false), in: mail)
        }
        let closed = height(ConversationFiles(files: files).environment(store))
        let open = height(ConversationFiles(files: files, open: true).environment(store))
        #expect(closed == FileSize.row)
        // Its rows, and "Save all" under them.
        #expect(open == FileSize.row * 4 + FileSize.chip + 12)
    }
}
