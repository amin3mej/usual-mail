import Foundation
import Testing
import UsualMailKit

@testable import UsualMailUI

/// What each key does where it is pressed (`KeyStep`): as the bar's buttons and a row's menu would, and nothing where
/// they don't offer it.
struct KeyStepTests {
    private static let sample = SampleData.bundled

    private func mail(_ change: (inout MailThread) -> Void = { _ in }) -> MailThread {
        var mail = Self.sample.threads.first { $0.id == "thr_1" }!
        mail.screened = false
        mail.done = false
        mail.stack = nil
        mail.answerOwedBy = nil
        change(&mail)
        return mail
    }

    /// A list with an unread mail chosen, on a server with everything.
    private func list(_ mail: MailThread?, _ change: (inout KeyPlace) -> Void = { _ in }) -> KeyPlace {
        var here = KeyPlace()
        here.hasRows = true
        here.hasRow = true
        here.mail = mail
        here.unread = true
        here.answers = mail == nil ? [] : [.reply, .forward]
        here.task = .add
        here.tasks = true
        here.writes = true
        here.profile = "inb_harbor"
        here.now = Self.sample.now
        change(&here)
        return here
    }

    private func reading(_ mail: MailThread?) -> KeyPlace {
        list(mail) {
            $0.reading = true
            $0.hasRow = false
        }
    }

    @Test func jAndKMoveEverywhereAndTheArrowsOnlyInAList() {
        let (row, open) = (list(mail()), reading(mail()))
        #expect(KeyStep(.next, at: row) == .move(1))
        #expect(KeyStep(.previous, at: row) == .move(-1))
        #expect(KeyStep(.next, at: open) == .move(1))
        #expect(KeyStep(.previous, at: open) == .move(-1))
        #expect(KeyStep(.down, at: row) == .move(1))
        #expect(KeyStep(.up, at: row) == .move(-1))
        // A mail to read, or a page without rows, moves under them.
        #expect(KeyStep(.down, at: open) == .scroll(.lines(down: true)))
        #expect(KeyStep(.up, at: open) == .scroll(.lines(down: false)))
        #expect(KeyStep(.down, at: KeyPlace()) == .scroll(.lines(down: true)))
        #expect(KeyStep(.scroll(.page(down: true)), at: open) == .scroll(.page(down: true)))
    }

    @Test func returnOpensTheChosenRowAndUGoesBack() {
        let (row, open) = (list(mail()), reading(mail()))
        #expect(KeyStep(.open, at: row) == .open)
        #expect(KeyStep(.open, at: open) == nil)
        #expect(KeyStep(.open, at: list(nil) { $0.hasRow = false }) == nil)
        #expect(KeyStep(.back, at: open) == .back)
        #expect(KeyStep(.back, at: row) == nil)
        // On an open mail Esc is its back button's.
        #expect(KeyStep(.escape, at: open) == nil)
        #expect(KeyStep(.escape, at: row) == .hide)
        #expect(KeyStep(.escape, at: list(nil) { $0.hasRow = false }) == nil)
    }

    @Test func eArchivesAndNeverBringsBack() {
        #expect(KeyStep(.archive, at: list(mail())) == .act(.done))
        #expect(KeyStep(.archive, at: reading(mail())) == .act(.done))
        #expect(KeyStep(.archive, at: reading(mail { $0.done = true })) == nil)
    }

    @Test func eSaysNoReplyIsNeededWhereTheRowsCheckDoes() {
        let theirs = mail { $0.answerOwedBy = .them }
        #expect(KeyStep(.archive, at: list(theirs) { $0.owedBy = .them }) == .act(.noAnswer))
        // Archived long ago, still waiting for them: open, or found by search.
        #expect(
            KeyStep(
                .archive,
                at: reading(
                    mail {
                        $0.answerOwedBy = .them; $0.done = true
                    })) == .act(.noAnswer))
        // The person's own turn: archiving it takes it off the list too.
        let mine = mail { $0.answerOwedBy = .you }
        #expect(KeyStep(.archive, at: list(mine) { $0.owedBy = .you }) == .act(.done))
        #expect(KeyStep(.archive, at: list(theirs)) == .act(.done), "in another list it is archived as any mail")
    }

    @Test func sAndTPutAMailOnItsListAndTakeItOff() {
        #expect(KeyStep(.pin, at: list(mail())) == .act(.stack(.setAside)))
        #expect(KeyStep(.pin, at: list(mail { $0.stack = .setAside })) == .act(.unstack))
        #expect(KeyStep(.pin, at: list(mail { $0.stack = .replyLater })) == .act(.stack(.setAside)))
        #expect(KeyStep(.replyLater, at: list(mail())) == .act(.stack(.replyLater)))
        #expect(KeyStep(.replyLater, at: list(mail { $0.stack = .replyLater })) == .act(.unstack))
    }

    @Test func readAndUnreadOnlyWhereTheyChangeSomething() {
        let (unread, read) = (list(mail()), list(mail()) { $0.unread = false })
        #expect(KeyStep(.read, at: unread) == .act(.read))
        #expect(KeyStep(.read, at: read) == nil)
        #expect(KeyStep(.unread, at: read) == .act(.unread))
        #expect(KeyStep(.unread, at: unread) == nil)
    }

    @Test func aTaskIsAddedOrTakenOffAsTheMenuOffers() {
        #expect(KeyStep(.task, at: list(mail())) == .act(.task()))
        #expect(KeyStep(.task, at: list(mail()) { $0.task = .notTask }) == .act(.notTask))
        #expect(KeyStep(.task, at: list(mail()) { $0.task = nil }) == nil)
    }

    @Test func bAsksWhenAndTheHashTrashes() {
        #expect(KeyStep(.snooze, at: list(mail())) == .snooze)
        #expect(KeyStep(.trash, at: reading(mail())) == .act(.trash))
    }

    @Test func rAnswersTheSenderAndAEveryone() {
        let row = list(mail())
        #expect(KeyStep(.answer(.reply), at: row) == .compose(.reply(threadId: "thr_1")))
        // Whether there is anyone else isn't known until the mail is opened; the composer knows.
        #expect(KeyStep(.answer(.replyAll), at: row) == .compose(.reply(threadId: "thr_1", all: true)))
        #expect(KeyStep(.answer(.forward), at: row) == .compose(.forward(threadId: "thr_1")))
        // On the mails others owe an answer on, R is the row's Nudge.
        let theirs = list(mail { $0.answerOwedBy = .them }) { $0.owedBy = .them }
        #expect(KeyStep(.answer(.reply), at: theirs) == .compose(.nudge(threadId: "thr_1")))
        #expect(KeyStep(.answer(.forward), at: theirs) == .compose(.forward(threadId: "thr_1")))
        // Where nothing can be written, nothing is offered.
        let quiet = list(mail()) { $0.answers = [] }
        for answer in Answer.allCases { #expect(KeyStep(.answer(answer), at: quiet) == nil) }
    }

    @Test func aMailInScreeningIsLetInOrBlockedAndNothingElse() {
        let screened = list(mail { $0.screened = true }) { $0.answers = [] }
        #expect(KeyStep(.letIn, at: screened) == .act(.allowSender))
        #expect(KeyStep(.block, at: screened) == .act(.blockSender))
        let others: [MailKey] = [
            .archive, .snooze, .pin, .replyLater, .trash, .read, .unread, .task, .answer(.reply), .answer(.replyAll),
        ]
        for key in others { #expect(KeyStep(key, at: screened) == nil, "\(key)") }
        // And a sender already let in is neither.
        #expect(KeyStep(.letIn, at: list(mail())) == nil)
        #expect(KeyStep(.block, at: list(mail())) == nil)
    }

    @Test func aDraftsRowOnlyOpens() {
        let draft = list(nil) { $0.task = nil }
        #expect(KeyStep(.open, at: draft) == .open)
        for key in [MailKey.archive, .snooze, .pin, .trash, .read, .unread, .task, .answer(.reply), .letIn] {
            #expect(KeyStep(key, at: draft) == nil, "\(key)")
        }
    }

    @Test func aNewMailIsFromTheProfileShowing() {
        guard case .compose(let target)? = KeyStep(.write, at: list(mail())) else {
            Issue.record("C starts a mail")
            return
        }
        #expect(target.kind == .new && target.inboxId == "inb_harbor")
        #expect(KeyStep(.write, at: list(mail()) { $0.writes = false }) == nil)
    }

    @Test func tasksIsAPlaceOnlyWhereThereAreTasks() {
        #expect(KeyStep(.place(.tab(.tasks)), at: list(mail())) == .go(.tab(.tasks)))
        #expect(KeyStep(.place(.tab(.tasks)), at: list(mail()) { $0.tasks = false }) == nil)
        #expect(KeyStep(.place(.pinned), at: list(mail()) { $0.tasks = false }) == .go(.pinned))
    }

    @Test func searchsResultsKeepTheirOwnKeys() {
        let results = list(mail()) { $0.searching = true }
        let theirs: [MailKey] = [
            .next, .previous, .up, .down, .open, .back, .escape, .scroll(.page(down: true)), .archive, .answer(.reply),
        ]
        for key in theirs { #expect(KeyStep(key, at: results) == nil, "\(key)") }
        #expect(KeyStep(.undo, at: results) == .undo)
        #expect(KeyStep(.help, at: results) == .help)
        #expect(KeyStep(.search, at: results) == .search)
        #expect(KeyStep(.write, at: results) != nil)
        #expect(KeyStep(.place(.pinned), at: results) == .go(.pinned))
    }
}
