import Foundation
import SwiftUI
import Testing
import UsualMailKit

@testable import UsualMailUI

/// Which answers an open mail offers, where they lead, and where the bar has Reply.
@MainActor
struct AnswerTests {
    private let sample = SampleData.bundled
    private func thread(_ id: String) throws -> MailThread { try #require(sample.threads.first { $0.id == id }) }
    private func detail(_ id: String, _ change: (inout Message) -> Void = { _ in }) throws -> ThreadDetail {
        var messages = sample.messages.filter { $0.threadId == id }
        change(&messages[messages.count - 1])
        return ThreadDetail(thread: try thread(id), messages: messages, drafts: [])
    }

    @Test func everyoneIsOfferedOnlyWhereItReachesMorePeople() throws {
        let northwind = sample.inboxes[0]
        #expect(
            Answer.offered(on: try thread("thr_1"), detail: try detail("thr_1"), in: northwind) == [.reply, .forward])
        let copied = try detail("thr_1") { $0.cc = [Address(name: "Sam", email: "sam@lumen.example")] }
        #expect(Answer.offered(on: copied.thread, detail: copied, in: northwind) == Answer.allCases)
        // Copied to the person's own other address: nobody more.
        let own = try detail("thr_1") { $0.cc = [Address(email: "billing@northwind.example")] }
        #expect(Answer.offered(on: own.thread, detail: own, in: northwind) == [.reply, .forward])
    }

    /// The owner's words of 2026-12-29: "transparent background" and "no border, be text buttons".
    @Test func atAMailsFootTheyAreWordsAlone() throws {
        let mail = try detail("thr_1") { $0.cc = [Address(name: "Sam", email: "sam@lumen.example")] }
        let row = try Picture(
            of: AnswerButtons(thread: mail.thread, detail: mail, inbox: sample.inboxes[0])
                .environment(\.compose, ComposeAction { _ in })
                .frame(width: 370, height: PaperButtonLabel.height, alignment: .leading)
                .background(Color(red: 0.8, green: 0.8, blue: 0.8)))
        let whole = CGRect(x: 0, y: 0, width: 370, height: PaperButtonLabel.height)
        #expect(row.count(in: whole) { $0.luma < 100 } > 300, "their icons and words")
        #expect(row.count(in: whole) { $0.luma > 207 } == 0, "nothing white behind them")
        #expect(row.count(in: CGRect(x: 0, y: 0, width: 370, height: 4)) { $0.luma < 200 } == 0, "no line round them")
        #expect(row.count(in: CGRect(x: 0, y: 0, width: 4, height: 30)) { $0.luma < 200 } > 0, "in line with the mail")
    }

    /// The owner's words of 2026-12-29: "a translate button next to the reply and forward and other buttons, like another
    /// text button". On the iPhone the four stand in one line at 393 points and wider.
    @Test func translateComesAfterThem() throws {
        let mail = try detail("thr_1") { $0.cc = [Address(name: "Sam", email: "sam@lumen.example")] }
        func size(_ detail: ThreadDetail, _ phase: MailTranslation.Phase?, note: String? = nil) -> CGSize {
            let translate = phase.map { TranslateButton(phase: $0, language: "en") {} }
            let row = AnswerButtons(
                thread: detail.thread, detail: detail, inbox: sample.inboxes[0], translate: translate, note: note)
            return NSHostingView(rootView: row.environment(\.compose, ComposeAction { _ in })).fittingSize
        }
        #expect(Theme.registerFonts().isEmpty)
        let height = PaperButtonLabel.height
        #expect(size(mail, .original).width > size(mail, nil).width + 60 && size(mail, .original).height == height)
        #expect(size(mail, .asking) == size(mail, .original), "nothing moves while it asks")
        #expect(size(mail, .translated).width < size(mail, .original).width, "nor out of the line after")
        #expect(size(mail, .original, note: "This mail is already in English.").height > height + 10)
        // A stranger's mail has it alone; without the AI, nothing.
        let stranger = try detail("thr_5")
        #expect(size(stranger, .original).height == height && size(stranger, nil).height == 0)
    }

    @Test func aStrangerInScreeningIsLetInFirst() throws {
        let stranger = try thread("thr_5")
        #expect(stranger.screened)
        #expect(Answer.offered(on: stranger, detail: nil, in: nil).isEmpty)
    }

    @Test func untilItsMessagesAreHereTheTwoThatAlwaysHold() throws {
        #expect(Answer.offered(on: try thread("thr_1"), detail: nil, in: nil) == [.reply, .forward])
        #expect(Answer.offered(on: try thread("thr_1"), detail: try detail("thr_16"), in: nil) == [.reply, .forward])
    }

    @Test func eachOpensItsComposer() {
        #expect(Answer.reply.target(threadID: "thr_1") == .reply(threadId: "thr_1"))
        #expect(Answer.replyAll.target(threadID: "thr_1") == .reply(threadId: "thr_1", all: true))
        #expect(Answer.forward.target(threadID: "thr_1") == .forward(threadId: "thr_1"))
    }

    @Test func aServerThatHoldsNothingBackOffersNone() async throws {
        let store = try await heldStore()
        #expect(store.answers(to: try thread("thr_1")) == [.reply, .forward])
        #expect(store.answers(to: nil).isEmpty)
        #expect(store.openMail("thr_1")?.id == "thr_1" && store.openMail(nil) == nil)
        #expect(store.openMail("thr_none") == nil)
        // Before 0.4.0 an inbox doesn't say how it sends.
        var older = sample
        for index in older.inboxes.indices { older.inboxes[index].sending = nil }
        #expect(try await heldStore(older).answers(to: try thread("thr_1")).isEmpty)
    }

    @Test func theMacsBarStartsWithReplyAndTheIPhonesHasNoRoomForIt() {
        let place = Place.tab(.home)
        let mac = TopBar.items(place: place, reading: true, reply: true)
        #expect(
            mac.suffix(6) == [
                .action(.reply), .action(.replyLater), .action(.pin), .action(.snooze), .action(.archive),
                .action(.more),
            ])
        #expect(!TopBar.items(place: place, reading: true).contains(.action(.reply)))
        #expect(BarAction.mailActions.count == 5)
        // The back capsule, the five and a sixth: over the 370 points a 402-wide iPhone's row has.
        let six = CGFloat(7) * ControlSize.phone.height + CGFloat(6) * ControlSize.spacing
        let five = CGFloat(6) * ControlSize.phone.height + CGFloat(5) * ControlSize.spacing
        #expect(six > 343 && five <= 343)
    }
}
