import Foundation
import SwiftUI
import Testing

@testable import UsualMailKit
@testable import UsualMailUI

/// What the undo strip says of an action on several mails, of all of a sender's mail, and of what didn't happen
/// (`ActionWords`, `UndoneWords`).
@MainActor
struct StripWordsTests {
    private static let time = Date(timeIntervalSince1970: 1_800_000_000)

    /// Every action a row, the bar or the keys can ask for.
    private static let actions: [ActionInput] = [
        .done, .read, .unread, .stack(.replyLater), .stack(.setAside), .unstack, .comeBack(at: time),
        .comeBack(at: time, ifNoReply: true), .cancelComeBack, .categorize(.newsletter), .categorize(.invoice),
        .categorize(.receipt), .categorize(.conversation), .categorize(.notification), .task(), .notTask, .noAnswer,
        .trash, .allowSender, .blockSender,
    ]

    private func recent(_ action: ActionInput, count: Int, words: String? = nil) throws -> RecentAction {
        let record = try #require(SampleData.bundled.actions.first)
        return RecentAction(action: action, records: Array(repeating: record, count: count), words: words)
    }

    private func whole(_ action: ActionInput, count: Int, from name: String) -> RecentAction {
        RecentAction(
            action: action, records: [],
            sender: .init(
                key: SenderKey(inboxId: "inb_northwind", address: "news@bulk.example"), name: name, batch: "bat_1",
                changed: count))
    }

    private func refused(
        _ action: ActionInput, count: Int = 14, _ reason: RefusedAsk.Reason, from sender: String? = nil
    ) -> String {
        ActionWords.refused(RefusedAsk(id: 1, action: action, count: count, reason: reason, sender: sender))
    }

    @Test func oneMailIsSaidAsBefore() throws {
        for action in Self.actions {
            #expect(try ActionWords.done(recent(action, count: 1)) == ActionWords.done(action))
        }
        #expect(try ActionWords.done(recent(.allowSender, count: 1, words: "Unblocked.")) == "Unblocked.")
    }

    @Test func severalAreCounted() throws {
        let until = Self.time.formatted(.dateTime.weekday(.wide).hour().minute())
        let expected: [String] = [
            "Archived 14 mails.", "Marked 14 mails as read.", "Marked 14 mails as unread.",
            "Moved 14 mails to To reply.", "Pinned 14 mails.", "Took 14 mails off their list.",
            "Snoozed 14 mails until \(until).", "Snoozed 14 mails until \(until), unless someone answers.",
            "Unsnoozed 14 mails.", "Moved 14 mails to the feed.", "Moved 14 mails to the paper trail as invoices.",
            "Moved 14 mails to the paper trail as receipts.", "Moved 14 mails to Home.", "Moved 14 mails to Updates.",
            "Added 14 mails to Tasks.", "Took 14 mails off Tasks.", "Marked 14 mails as needing no reply.",
            "Moved 14 mails to Trash.", "Let in 14 senders.", "Blocked 14 senders.",
        ]
        #expect(try Self.actions.map { try ActionWords.done(recent($0, count: 14)) } == expected)
        #expect(try ActionWords.done(recent(.done, count: 2)) == "Archived 2 mails.")
    }

    @Test func aWholeSendersNameTheSender() {
        #expect(ActionWords.done(whole(.done, count: 128, from: "GitHub")) == "Archived 128 mails from GitHub.")
        #expect(ActionWords.done(whole(.read, count: 3, from: "GitHub")) == "Marked 3 mails from GitHub as read.")
        #expect(ActionWords.done(whole(.trash, count: 1, from: "GitHub")) == "Moved one mail from GitHub to Trash.")
        // Where there is no room, not.
        #expect(
            ActionWords.done(whole(.read, count: 3, from: "GitHub"), namesSender: false) == "Marked 3 mails as read.")
        // A long name is cut, never the count or the words after it.
        #expect(
            ActionWords.done(whole(.read, count: 9, from: "The Fernhill Independent Booksellers"))
                == "Marked 9 mails from The Fernhill Indepe… as read.")
        #expect(ActionWords.done(whole(.done, count: 2, from: "Two\nlines")) == "Archived 2 mails from Two lines.")
    }

    // MARK: A rule

    private func kept(_ changed: Int, former: Rule? = nil) throws -> RecentAction {
        let rule = try #require(SampleData.bundled.rules.first { $0.id == "rul_1" })
        return RecentAction(
            rule: .init(rule: rule, former: former, batch: changed > 0 ? "bat_1" : nil, changed: changed))
    }

    @Test func aRuleIsSaidWithTheMailItSorted() throws {
        let rules = Dictionary(uniqueKeysWithValues: SampleData.bundled.rules.map { ($0.id, $0) })
        #expect(
            try [0, 1, 91].map { try ActionWords.done(kept($0)) }
                == ["Rule made.", "Rule made, and one mail sorted.", "Rule made, and 91 mails sorted."])
        #expect(try ActionWords.done(kept(2, former: rules["rul_1"])) == "Rule changed, and 2 mails sorted.")
        // An agent's suggestion, taken as it was or changed.
        #expect(try ActionWords.done(kept(0, former: rules["rul_4"])) == "Rule turned on.")
        // Longer than one mail's, as for several.
        #expect(try UndoStrip.time(for: kept(0)) == .seconds(10) && UndoStrip.time(for: kept(9)) == .seconds(10))
        #expect(try UndoStrip.time(for: recent(.done, count: 1)) == .seconds(6))
    }

    /// The rule is there whatever became of the mail, and some of that may be sorted.
    @Test func aRulesSortingRefusedLeavesTheRule() {
        func refused(_ reason: RefusedAsk.Reason) -> String {
            ActionWords.refused(RefusedAsk(id: 1, action: .done, count: 5, reason: reason, byRule: true))
        }
        #expect(
            refused(.offline)
                == "The rule is kept, but the mail already here couldn't be sorted: your server can't be reached.")
        #expect(
            refused(.server("This rule is off"))
                == "The rule is kept, but the mail already here couldn't be sorted. This rule is off.")
        #expect(refused(.mailbox(nil)) == "The rule is kept, but the mailbox refused some of its sorting.")
        #expect(
            refused(.mailbox("Over quota"))
                == "The rule is kept, but the mailbox refused some of its sorting. It said: Over quota.")
    }

    @Test func whatDidntHappenSaysWhy() {
        #expect(refused(.done, .offline) == "Couldn't archive 14 mails: your server can't be reached.")
        #expect(refused(.done, count: 1, .offline) == "Couldn't archive the mail: your server can't be reached.")
        #expect(
            refused(.read, .server("Too many tries. Wait a minute"), from: "GitHub")
                == "Couldn't mark 14 mails from GitHub as read. Too many tries. Wait a minute.")
        #expect(refused(.trash, .mailbox(nil)) == "Couldn't move 14 mails to Trash: the mailbox refused.")
        #expect(refused(.trash, .mailbox(" \n")) == "Couldn't move 14 mails to Trash: the mailbox refused.")
        #expect(
            refused(.trash, count: 1, .mailbox("Over quota"))
                == "Couldn't move the mail to Trash. The mailbox said: Over quota.")
        #expect(refused(.blockSender, count: 1, .offline) == "Couldn't block the sender: your server can't be reached.")
        #expect(
            refused(.unstack, count: 1, .mailbox(nil)) == "Couldn't take the mail off its list: the mailbox refused.")
        // A whole sentence of the app's own is said as it is.
        let words = TaskCheck.refusedWords(for: .done)
        #expect(refused(.done, .changed(words)) == words)
    }

    @Test func everyActionHasWordsForNotHappening() {
        for action in Self.actions {
            let line = refused(action, .offline)
            #expect(line.hasPrefix("Couldn't ") && !line.contains("change 14"), "\(line)")
        }
    }

    @Test func aLongReasonIsCut() {
        let line = refused(.done, .server(String(repeating: "word ", count: 60)))
        #expect(line.hasSuffix("…") && line.count < 150, "\(line.count)")
    }

    // MARK: Taken back

    private func undone(
        _ outcome: UndoneStep.Outcome = .undone, count: Int, left: Int = 0, from sender: String? = nil
    ) -> String {
        UndoneWords.line(UndoneStep(outcome: outcome, threadIDs: [], count: count, left: left, sender: sender))
    }

    @Test func whatWasTakenBackIsCountedToo() {
        #expect(undone(count: 128, from: "GitHub") == "Undone: 128 mails from GitHub")
        #expect(undone(count: 12, left: 2) == "Undone: 12 mails. 2 had changed since.")
        #expect(undone(count: 1) == "Undone: one mail")
        #expect(undone(.tooLate, count: 14, left: 14) == "Too late to undo: 14 mails")
        #expect(undone(.failed, count: 14, from: "GitHub") == "Couldn't undo: 14 mails from GitHub")
    }

    // MARK: How long

    @Test func severalMailsCanBeTakenBackLonger() throws {
        #expect(try UndoStrip.time(for: recent(.done, count: 1)) == .seconds(6))
        #expect(try UndoStrip.time(for: recent(.done, count: 2)) == .seconds(10))
        #expect(UndoStrip.time(for: whole(.done, count: 60, from: "GitHub")) == .seconds(10))
    }

    #if os(macOS)
        @Test func oneLineIsAsHighAsTheStripAndMoreGrow() {
            let short = NSHostingView(rootView: RefusedNote(words: refused(.done, .offline))).fittingSize
            #expect(short.height == UndoStrip.height, "\(short)")
            let long = NSHostingView(
                rootView: RefusedNote(words: refused(.done, .server(String(repeating: "word ", count: 60))))
                    .frame(width: 340)
            ).fittingSize
            #expect(long.height > UndoStrip.height + 10 && long.height < 100, "\(long)")
        }
    #endif
}
