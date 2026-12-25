import Foundation
import Testing
import UsualMailKit

@testable import UsualMailUI

/// The composer's small parts: how people and files lay out, when a typed address is done with, its words, and the
/// launch option that opens it.
@MainActor
struct ComposeWordsTests {
    // MARK: Chips on lines

    @Test func chipsFillALineThenGoOn() {
        let layout = FlowLayout(spacing: 6)
        let sizes = [CGSize(width: 100, height: 22), CGSize(width: 90, height: 22), CGSize(width: 50, height: 22)]
        let placed = layout.arrange(sizes, width: 200)
        #expect(placed.frames.map(\.origin) == [CGPoint(x: 0, y: 0), CGPoint(x: 106, y: 0), CGPoint(x: 0, y: 28)])
        #expect(placed.size == CGSize(width: 196, height: 50))
        #expect(layout.arrange(sizes, width: .infinity).size == CGSize(width: 252, height: 22))
        #expect(layout.arrange([], width: 200).size == .zero)
        // Never wider than the whole, and each in the middle of its line.
        let uneven = layout.arrange([CGSize(width: 300, height: 40), CGSize(width: 10, height: 20)], width: 320)
        #expect(
            uneven.frames == [CGRect(x: 0, y: 0, width: 300, height: 40), CGRect(x: 306, y: 10, width: 10, height: 20)])
        #expect(layout.arrange([CGSize(width: 300, height: 40)], width: 200).frames[0].width == 200)
    }

    @Test func theFieldTakesTheRestOfItsLineOrOneOfItsOwn() {
        let chip = CGSize(width: 100, height: 22)
        let field = CGSize(width: 10, height: 22)
        let layout = FlowLayout(spacing: 6, fillsLast: true, leastLast: 120)
        #expect(layout.arrange([chip, field], width: 260).frames[1] == CGRect(x: 106, y: 0, width: 154, height: 22))
        #expect(layout.arrange([chip, field], width: 200).frames[1] == CGRect(x: 0, y: 28, width: 200, height: 22))
        // Empty, a little room beside the last chip does.
        let empty = FlowLayout(spacing: 6, fillsLast: true, leastLast: 24)
        #expect(empty.arrange([chip, field], width: 200).frames[1] == CGRect(x: 106, y: 0, width: 94, height: 22))
        #expect(layout.arrange([field], width: 200).frames[0].width == 200)
    }

    @Test func aSheetsButtonsEndAtTheRightOnEveryLine() {
        let layout = FlowLayout(spacing: 12, trailing: true)
        let sizes = [CGSize(width: 80, height: 30), CGSize(width: 70, height: 30), CGSize(width: 130, height: 30)]
        let one = layout.arrange(sizes, width: 400)
        #expect(one.frames.map(\.minX) == [96, 188, 270] && one.size == CGSize(width: 400, height: 30))
        let two = layout.arrange(sizes, width: 250)
        #expect(two.frames.map(\.origin) == [CGPoint(x: 88, y: 0), CGPoint(x: 180, y: 0), CGPoint(x: 120, y: 36)])
        // Asked how wide it would like to be, it says so.
        #expect(layout.arrange(sizes, width: .infinity).size == CGSize(width: 304, height: 30))
    }

    // MARK: People

    @Test func aSeparatorOrASpaceAfterAWholeAddressEndsIt() {
        for text in [
            "maya@lumen.example,", "Maya Kim;", "maya@lumen.example ", "Maya <maya@lumen.example> ", "a@b.example\n",
        ] {
            #expect(PeopleField.ends(text), "\(text)")
        }
        for text in ["", "maya", "Maya ", "maya@lumen.example", "maya@ "] {
            #expect(!PeopleField.ends(text), "\(text)")
        }
    }

    @Test func returnTakesWhoeverFitsWhatIsTyped() {
        let now = SampleData.bundled.now
        let people = [("jan@firma.example", "Jan Somebody"), ("jana@home.example", "Jana Roth")]
            .map { Person(email: $0.0, name: $0.1, lastAt: now) }
        #expect(PeopleField.marked(people, typed: "jan", picked: nil) == 0)
        #expect(PeopleField.marked([], typed: "jan", picked: nil) == nil)
        // The arrows' choice, as long as it is shown.
        #expect(PeopleField.marked(people, typed: "jan", picked: "jana@home.example") == 1)
        #expect(PeopleField.marked(people, typed: "jan", picked: "janet@home.example") == 0)
        // An address typed whole is itself, not the longer one that begins so, and brings its owner's name.
        #expect(PeopleField.marked(people, typed: "jan@firma.ex", picked: nil) == nil)
        #expect(PeopleField.marked(people, typed: "Jana@Home.example", picked: nil) == 1)
        #expect(PeopleField.marked(people, typed: "Jana <jana@home.example>", picked: nil) == nil)
        // Not whole yet.
        for typed in ["jan@", "jan@firma", "jan@firma.", "jan@firma.e"] {
            #expect(PeopleField.marked(people, typed: typed, picked: nil) == 0, "\(typed)")
        }
    }

    @Test func foldedEveryoneIsOnOneLine() {
        let lotte = Address(name: "Lotte Brandt", email: "lotte@a.example")
        let quay = Address(name: "Quay", email: "quay@a.example")
        #expect(FoldedPeople.words(to: [lotte, quay], cc: [], bcc: []) == "Lotte Brandt, Quay")
        #expect(
            FoldedPeople.words(to: [lotte], cc: [quay], bcc: [Address(email: "x@a.example")])
                == "Lotte Brandt, Cc Quay, Bcc x@a.example")
        #expect(FoldedPeople.words(to: [], cc: [quay], bcc: []) == "Cc Quay")
        #expect(
            FoldedPeople.words(to: [lotte, quay], cc: [], bcc: []) { $0 == lotte }
                == "Lotte Brandt (lotte@a.example), Quay")
        #expect(FoldedPeople.words(to: [Address(email: "x@a.example")], cc: [], bcc: []) { _ in true } == "x@a.example")
    }

    @Test func aCompanysColourIsReadOrLeft() {
        #expect(InboxTint.rgb("#2F6FED") == 0x2F6FED)
        for text in ["2F6FED", "#2F6FE", "#GGGGGG", ""] { #expect(InboxTint.rgb(text) == nil, "\(text)") }
    }

    // MARK: Words

    @Test func theMailAnsweredIsNamedOnALine() throws {
        let message = try #require(SampleData.bundled.messages.first { $0.id == "msg_1b" })
        #expect(AnsweredMail.line(message, kind: .reply).hasPrefix("Dana Whitfield wrote: Thanks. Could you confirm"))
        #expect(AnsweredMail.line(message, kind: .forward).hasPrefix("Goes along: Dana Whitfield, Thanks."))
        let own = try #require(SampleData.bundled.messages.first { $0.threadId == "thr_1" && $0.outgoing })
        #expect(AnsweredMail.line(own, kind: .reply).hasPrefix("You wrote: "))
    }

    @Test func anEmptyPageSaysWhatGoesThere() {
        #expect(ComposeView.prompt(.new) == "Write your mail")
        #expect(ComposeView.prompt(.reply) == "Write your answer")
        #expect(ComposeView.prompt(.reply, drafts: true) == "Write your answer, or a few words and press Draft")
        #expect(ComposeView.prompt(.new, drafts: true) == "Write your mail")
        #expect(ComposeView.prompt(.forward) == "Add a few words, or none")
    }

    @Test func filesSayTheirWeight() {
        #expect(FileWords.size(48_213).hasPrefix("48"))
        #expect(FileWords.size(2_400_000).contains("2") && FileWords.size(2_400_000).hasSuffix("MB"))
    }

    @Test func settingsSayWhereAddressesComeFrom() {
        #expect(SendingWords.signature(length: 10) == "Added under every mail from this inbox.")
        #expect(
            SendingWords.signature(length: SendingForm.longestSignature) == "Added under every mail from this inbox.")
        #expect(SendingWords.signature(length: SendingForm.longestSignature + 1) == "1 character too long.")
        #expect(SendingWords.signature(length: SendingForm.longestSignature + 12) == "12 characters too long.")
        #expect(SendingWords.gmailAddresses(some: true).hasPrefix("From Gmail's settings"))
        #expect(SendingWords.gmailAddresses(some: false).hasPrefix("None. Add them in Gmail's settings"))
    }

    // MARK: Opening it at launch

    @Test func aLaunchOptionOpensTheComposer() {
        func opened(_ what: String, thread: String? = nil, inbox: String? = nil) -> ComposeTarget? {
            let given = ["UsualMailCompose": what, "UsualMailThread": thread, "UsualMailInbox": inbox]
            return LaunchOptions { given[$0] ?? nil }.compose
        }
        #expect(opened("new")?.kind == .new && opened("new")?.inboxId == nil)
        #expect(opened("new", inbox: "inb_harbor")?.inboxId == "inb_harbor")
        #expect(opened("draft:drf_1") == .draft("drf_1"))
        #expect(opened("reply", thread: "thr_1") == .reply(threadId: "thr_1"))
        #expect(opened("replyAll", thread: "thr_1") == .reply(threadId: "thr_1", all: true))
        #expect(opened("forward", thread: "thr_1") == .forward(threadId: "thr_1"))
        #expect(opened("reply") == nil && opened("nonsense", thread: "thr_1") == nil)
        #expect(LaunchOptions { _ in nil }.compose == nil)
        // The mails that wait on To reply, one by one.
        #expect(LaunchOptions { $0 == "UsualMailCompose" ? "all" : nil }.answersAll)
        #expect(opened("all", thread: "thr_1") == nil && !LaunchOptions { _ in nil }.answersAll)
    }
}
