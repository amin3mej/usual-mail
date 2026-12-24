import AppKit
import SwiftUI
import Testing

@testable import UsualMailKit
@testable import UsualMailUI

/// Answering one by one, as it is shown: its words, the mail over the answer, and the page at the end.
@MainActor
struct ReplySessionViewTests {
    private let items = [
        ReplySession.Item(threadId: "thr_7", owed: false), ReplySession.Item(threadId: "thr_16", owed: true),
    ]

    @Test func howItWentIsSaidInAWordOrTwo() {
        #expect(SessionWords.outcome(sent: 0, left: 0) == "Nothing waits for your answer any more.")
        #expect(SessionWords.outcome(sent: 1, left: 0) == "You answered one mail.")
        #expect(SessionWords.outcome(sent: 3, left: 1) == "You answered 3 mails. One still waits in To reply.")
        #expect(SessionWords.outcome(sent: 0, left: 2) == "2 still wait in To reply.")
    }

    @Test func eachMailSaysWhereItIsAndWhatPutsItAway() async throws {
        let session = ReplySession(items, store: try await heldStore())
        session.start()
        #expect(SessionWords.place(session) == "1 of 2")
        #expect(SessionWords.now(session) == "Mail 1 of 2, from Lotte Brandt")
        #expect(SessionWords.settle(items[0]) == "Archive" && SessionWords.settle(items[1]) == "No reply needed")
        try await waitUntil("it opened") { session.composer?.phase == .writing }
        await session.next()
        #expect(SessionWords.now(session) == "Mail 2 of 2, from Sam Okafor")
        await session.next()
        #expect(SessionWords.now(session) == "That was the last one.")
    }

    @Test func earlierMailsAreOneLine() {
        #expect(MailPage.earlier(1) == "1 earlier mail" && MailPage.earlier(4) == "4 earlier mails")
    }

    @Test func aMailIsCutOnlyWhenThatGivesTheAnswerRoom() {
        #expect(!SessionMail.cuts(100, at: 220) && !SessionMail.cuts(270, at: 220))
        #expect(SessionMail.cuts(300, at: 220))
    }

    /// The mail over the answer, 600 wide: as tall as it is, up to the room it is given.
    @Test func theMailTakesItsShareAndNoMore() async throws {
        #expect(Theme.registerFonts().isEmpty)
        let store = try await heldStore()
        let model = ComposeModel(.reply(threadId: "thr_7"), store: store)
        await model.open()
        func height(_ model: ComposeModel, room: CGFloat, folded: Bool = false) -> CGFloat {
            let mail = SessionMail(model: model, folded: folded, height: room) {}
            return NSHostingView(rootView: mail.environment(store).frame(width: 600)).fittingSize.height
        }
        let whole = height(model, room: 1_000)
        #expect(whole > 120 && whole < 400)
        #expect(height(model, room: 110) == 110)
        // While the iPhone's keyboard is up, a line.
        #expect(height(model, room: 1_000, folded: true) == ComposeType.row)
    }
}
