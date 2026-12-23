import Foundation
import Testing
import UsualMailKit

@testable import UsualMailUI

/// Drafts in words: whose they are, whom they go to, how they stand, and Drafts' sections.
@MainActor
struct DraftWordsTests {
    private let sample = SampleData.bundled
    private func draft(_ id: String, _ change: (inout Draft) -> Void = { _ in }) throws -> Draft {
        var draft = try #require(sample.drafts.first { $0.id == id })
        change(&draft)
        return draft
    }

    @Test func aLineSaysWhoseItIsAndWhomItGoesTo() throws {
        #expect(DraftWords.people(try draft("drf_1")) == "Claude Code's draft to Dana Whitfield")
        #expect(DraftWords.people(try draft("drf_3")) == "To Ines Carvalho")
        #expect(DraftWords.people(try draft("drf_3") { $0.to = [] }) == "To no one yet")
        #expect(
            DraftWords.people(try draft("drf_1") { $0.createdBy = .agent(agentId: "a", name: "") })
                == "An agent's draft to Dana Whitfield")
        #expect(DraftWords.line(try draft("drf_4")).hasPrefix("To Kestrel Roasters - Hello, Please send us 12 kg"))
    }

    @Test func withoutWordsItsFilesSpeak() throws {
        #expect(DraftWords.preview(try draft("drf_3") { $0.body = " \n " }) == "Workshop-notes.pdf")
        #expect(DraftWords.line(try draft("drf_4") { $0.body = "" }) == "To Kestrel Roasters")
    }

    @Test func underAMailItSaysHowItStandsAndWhatToDo() throws {
        func said(_ draft: Draft) -> [String?] { [DraftWords.title(draft, now: sample.now), DraftWords.action(draft)] }
        #expect(said(try draft("drf_1")) == ["Claude Code wrote an answer for you", "Read and send"])
        #expect(
            said(try draft("drf_1") { $0.createdBy = .person(deviceId: "d") }) == [
                "Your unfinished answer", "Go on writing",
            ])
        #expect(said(try draft("drf_4")) == ["This didn't go out", "Open"])
        #expect(said(try draft("drf_4") { $0.state = .sending }) == ["Sending…", nil])
        #expect(said(try draft("drf_2")) == ["Sent", nil])
        let planned = said(try draft("drf_3"))
        #expect(planned[0]?.hasPrefix("Goes out tomorrow at ") == true && planned[1] == "Open")
    }

    @Test func aFailedOneAlwaysHasAReason() throws {
        #expect(DraftWords.failure(try draft("drf_4"))?.hasPrefix("The mail server refused") == true)
        #expect(DraftWords.failure(try draft("drf_4") { $0.error = nil }) == "It didn't go out.")
        #expect(DraftWords.failure(try draft("drf_1")) == nil)
    }

    @Test func whatNeedsThePersonComesFirst() throws {
        let sooner = try draft("drf_3") {
            $0.id = "drf_9"
            $0.sendAt = $0.sendAt?.addingTimeInterval(-3600)
        }
        let sections = DraftSections.sections(sample.drafts.filter { $0.state != .sent } + [sooner])
        #expect(sections.map(\.title) == ["Didn't go out", "Going out later", "Not finished"])
        #expect(sections.map { $0.rows.map(\.id) } == [["drf_4"], ["drf_9", "drf_3"], ["drf_1"]])
    }

    @Test func aSentOneShowsUnderItsMailOnlyWithSomethingToKnow() throws {
        let quiet = try draft("drf_2") { $0.note = nil }
        #expect(ThreadDrafts.shown([try draft("drf_1"), try draft("drf_2"), quiet]).map(\.id) == ["drf_1", "drf_2"])
    }
}
