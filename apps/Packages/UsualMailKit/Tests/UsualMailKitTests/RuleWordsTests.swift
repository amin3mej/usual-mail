import Foundation
import Testing

@testable import UsualMailKit

/// A rule as a sentence (`RuleWords`).
struct RuleWordsTests {
    private let parcelway = RuleMatch(from: "updates@parcelway.example")

    private func sentence(_ match: RuleMatch, _ then: ActionInput..., name: String? = nil) -> String {
        RuleWords.sentence(match: match, name: name, then: then)
    }

    @Test func itSaysWhoseMailAndWhatHappensToIt() {
        #expect(
            sentence(parcelway, .categorize(.notification), .read, .done, name: "Parcelway")
                == "Mail from Parcelway (updates@parcelway.example) is an update, marked as read and archived")
        #expect(
            sentence(parcelway, .categorize(.receipt), .done)
                == "Mail from updates@parcelway.example is a receipt and archived")
        #expect(sentence(parcelway, .done) == "Mail from updates@parcelway.example is archived")
        // The address stands for a sender whose name is only that, or nothing.
        #expect(
            sentence(parcelway, .trash, name: "Updates@Parcelway.example")
                == "Mail from updates@parcelway.example is moved to Trash")
        #expect(sentence(parcelway, .trash, name: " \n") == "Mail from updates@parcelway.example is moved to Trash")
    }

    @Test func everyActionHasItsWords() {
        let words: [(ActionInput, String)] = [
            (.categorize(.conversation), "a conversation"), (.categorize(.newsletter), "a newsletter"),
            (.categorize(.invoice), "an invoice"), (.categorize(.receipt), "a receipt"),
            (.categorize(.notification), "an update"), (.categorize(.otp), "a one-time code"),
            (.categorize(.unknown("offer")), "sorted as offer"), (.done, "archived"), (.read, "marked as read"),
            (.stack(.replyLater), "put in To reply"), (.stack(.setAside), "pinned"), (.trash, "moved to Trash"),
            (.task(nil), "a task"), (.notTask, "never a task"), (.allowSender, "let in"), (.blockSender, "blocked"),
            (.unknown(kind: "mute", payload: .null), "more"),
        ]
        for (action, said) in words {
            #expect(sentence(parcelway, action) == "Mail from updates@parcelway.example is \(said)")
        }
    }

    @Test func everyFieldOfAMatchIsSaid() {
        let matches: [(RuleMatch, String)] = [
            (RuleMatch(domain: "parcelway.example"), "Mail from everyone at parcelway.example"),
            (RuleMatch(listId: "weekly.example"), "Mail from the list weekly.example"),
            (
                RuleMatch(from: "a@b.example", listId: "weekly.example"),
                "Mail from a@b.example on the list weekly.example"
            ),
            (RuleMatch(to: "me+shop@b.example"), "Mail to me+shop@b.example"),
            (RuleMatch(subjectContains: "shipped"), "Mail with “shipped” in the subject"),
            (RuleMatch(automated: true), "Automatic mail"), (RuleMatch(automated: false), "Personal mail"),
            (
                RuleMatch(domain: "b.example", subjectContains: "shipped", to: "c@d.example", automated: true),
                "Automatic mail from everyone at b.example to c@d.example with “shipped” in the subject"
            ),
        ]
        for (match, said) in matches { #expect(RuleWords.whose(match) == said) }
    }

    @Test func longWordsAreCutAndLinesJoined() {
        let name = String(repeating: "n", count: 41)
        #expect(
            RuleWords.whose(parcelway, name: name)
                == "Mail from \(String(repeating: "n", count: 39))… (updates@parcelway.example)")
        #expect(
            RuleWords.whose(parcelway, name: "Parcelway\n  Updates")
                == "Mail from Parcelway Updates (updates@parcelway.example)")
        let subject = String(repeating: "s", count: 81)
        #expect(
            RuleWords.whose(RuleMatch(subjectContains: subject))
                == "Mail with “\(String(repeating: "s", count: 79))…” in the subject")
        let fits = String(repeating: "s", count: 80)
        #expect(RuleWords.whose(RuleMatch(subjectContains: fits)) == "Mail with “\(fits)” in the subject")
    }
}
