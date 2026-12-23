import Foundation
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
