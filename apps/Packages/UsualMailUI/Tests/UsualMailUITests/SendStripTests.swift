import Foundation
import Testing

@testable import UsualMailKit
@testable import UsualMailUI

/// The strip after Send: what it says while a mail is held, planned, sent or refused, and how long it stays.
@MainActor
struct SendStripTests {
    private let now = SampleData.bundled.now

    private func words(
        _ state: OutgoingMail.State, to people: [Address] = [Address(name: "Maya Kim", email: "m@a.example")]
    )
        throws -> String
    {
        var draft = try #require(SampleData.bundled.drafts.first)
        (draft.to, draft.cc, draft.bcc) = (people, [], [])
        return SendStripWords.words(OutgoingMail(draft, state: state), now: now)
    }

    @Test func itSaysWhomAndHowItStands() throws {
        #expect(try words(.held(until: now)) == "Sending to Maya Kim…")
        #expect(try words(.going) == "Sending to Maya Kim…")
        #expect(try words(.sent(note: nil)) == "Sent to Maya Kim.")
        #expect(try words(.sent(note: "No copy was saved.")) == "Sent to Maya Kim. No copy was saved.")
        #expect(
            try words(.failed("The server refused it."))
                == "Your mail to Maya Kim didn't go out. The server refused it.")
        #expect(try words(.failed(""), to: []) == "Your mail didn't go out.")
        let planned = try words(.planned(now.addingTimeInterval(7 * 86_400)))
        #expect(planned.hasPrefix("Goes out to Maya Kim 23 Nov at ") && planned.hasSuffix("."))
    }

    @Test func whatIsOverGoesAndWhatFailedStays() {
        #expect(SendStripWords.stays(.sent(note: nil)) == 4)
        #expect(SendStripWords.stays(.sent(note: "Something to know.")) == 15)
        #expect(SendStripWords.stays(.planned(now)) == 8)
        for state in [OutgoingMail.State.held(until: now), .going, .failed("Refused.")] {
            #expect(SendStripWords.stays(state) == nil)
        }
    }
}
