import Foundation
import Testing

@testable import UsualMailKit
@testable import UsualMailUI

/// What a sender's page says of them and offers to do (`SenderWords`, `SenderOffer`), its rows' words
/// (`SenderRowWords`), and the way to it from a mail (`SenderLink`).
struct SenderWordsTests {
    private static let now = MailJSON.parseTime("2026-11-16T09:30:00Z")!
    private static let utc = TimeZone(identifier: "UTC")!

    private func mail(
        _ threads: Int = 128, open: Int = 0, unread: Int = 0, messages: Int? = nil,
        since: String? = "2024-03-12T08:00:00Z", standing: SenderStanding = .letIn, unsubscribe: Unsubscribe? = nil
    ) -> SenderMail {
        SenderMail(
            inboxId: "inb_northwind", address: "issue@weeklybuild.example", name: "The Weekly Build",
            standing: standing, threads: threads, open: open, unread: unread, messages: messages ?? threads,
            firstAt: since.flatMap(MailJSON.parseTime), unsubscribe: unsubscribe)
    }

    private func count(_ mail: SenderMail, in zone: TimeZone = utc) -> String {
        SenderWords.count(mail, now: Self.now, timeZone: zone)
    }

    private func asked(_ state: UnsubscribeState, url: String? = nil, detail: String? = nil) -> Unsubscribe {
        Unsubscribe(
            inboxId: "inb_northwind", address: "issue@weeklybuild.example", threadId: "thr_4", state: state, url: url,
            detail: detail, askedAt: Self.now, updatedAt: Self.now)
    }

    // MARK: How much it is

    @Test func howMuchTheySent() {
        #expect(count(mail(open: 12, unread: 3)) == "128 mails since 12 Mar 2024 · 12 not archived · 3 unread")
        #expect(count(mail(open: 12)) == "128 mails since 12 Mar 2024 · 12 not archived")
        #expect(count(mail()) == "128 mails since 12 Mar 2024 · all archived")
        #expect(count(mail(unread: 2)) == "128 mails since 12 Mar 2024 · all archived · 2 unread")
        #expect(count(mail(0, since: nil)) == "No mail from them here.")
    }

    @Test func aConversationIsOneMailWithItsMessages() {
        #expect(
            count(mail(2, open: 2, messages: 9)) == "2 mails with 9 messages since 12 Mar 2024 · 2 not archived")
        #expect(count(mail(1, open: 1, messages: 4)) == "1 mail with 4 messages since 12 Mar 2024")
        // Their part of a conversation taken off the server: never fewer messages than mails.
        #expect(count(mail(3, open: 3, messages: 2)) == "3 mails since 12 Mar 2024 · 3 not archived")
    }

    @Test func oneMailIsSaidInAWord() {
        #expect(count(mail(1, open: 1)) == "1 mail")
        #expect(count(mail(1, open: 1, unread: 1)) == "1 mail · unread")
        #expect(count(mail(1)) == "1 mail · archived")
        #expect(count(mail(1, unread: 1)) == "1 mail · archived · unread")
    }

    @Test func thisYearsDayIsWithoutTheYearAndTodayIsntSaid() {
        #expect(count(mail(3, open: 3, since: "2026-02-09T08:00:00Z")) == "3 mails since 9 Feb · 3 not archived")
        #expect(count(mail(3, open: 3, since: "2025-12-31T08:00:00Z")) == "3 mails since 31 Dec 2025 · 3 not archived")
        #expect(count(mail(3, open: 3, since: "2026-11-16T01:00:00Z")) == "3 mails · 3 not archived")
        #expect(count(mail(3, open: 3, since: nil)) == "3 mails · 3 not archived")
        // The day where the person is: 15 November there, still.
        let honolulu = TimeZone(identifier: "Pacific/Honolulu")!
        #expect(
            count(mail(3, open: 3, since: "2026-11-15T09:00:00Z"), in: honolulu)
                == "3 mails since 14 Nov · 3 not archived")
    }

    @Test func howTheyStandIsSaidOnlyWhereItIsntAsUsual() {
        #expect(SenderWords.standing(.letIn) == nil && SenderWords.standing(.unknown("later")) == nil)
        #expect(SenderWords.standing(.blocked) == "Blocked: what they send arrives archived.")
        #expect(SenderWords.standing(.new) == "Not let in yet: what they send waits in Screening.")
        #expect(SenderWords.alerts(nil) == "Alerts" && SenderWords.alerts(.unknown("later")) == "Alerts")
        #expect(SenderWords.alerts(.always) == "Alerts: always" && SenderWords.alerts(.never) == "Alerts: never")
    }

    // MARK: What can be done

    private func offers(_ mail: SenderMail, sendsLists: Bool = false) -> [SenderOffer] {
        SenderOffer.all(for: mail, sendsLists: sendsLists)
    }

    @Test func onlyWhatChangesSomethingIsOffered() {
        #expect(offers(mail(open: 3, unread: 1)) == [.archive, .read, .trash, .block])
        #expect(offers(mail(open: 3)) == [.archive, .trash, .block])
        #expect(offers(mail(unread: 1)) == [.read, .trash, .block])
        #expect(offers(mail()) == [.trash, .block])
        #expect(offers(mail(0)) == [.block])
    }

    @Test func aSenderIsLetInOrBlockedFirstWhileNobodyHasDecided() {
        #expect(offers(mail(open: 3, unread: 3, standing: .new)) == [.letIn, .block, .archive, .read, .trash])
        // Blocked already: the way back alone.
        #expect(offers(mail(standing: .blocked)) == [.letIn, .trash])
        #expect(offers(mail(0, standing: .blocked)) == [.letIn])
        #expect(offers(mail(standing: .unknown("later"))) == [.trash, .block])
    }

    @Test func aListIsLeftOnlyOnce() {
        #expect(offers(mail(), sendsLists: true) == [.trash, .block, .unsubscribe])
        // Nothing of theirs left to answer.
        #expect(offers(mail(0), sendsLists: true) == [.block])
        for state in [UnsubscribeState.working, .done, .needsPerson, .unknown("later")] {
            #expect(offers(mail(standing: .blocked, unsubscribe: asked(state)), sendsLists: true) == [.letIn, .trash])
        }
        // It didn't work: it can be tried again.
        #expect(
            offers(mail(standing: .blocked, unsubscribe: asked(.failed)), sendsLists: true)
                == [.letIn, .trash, .unsubscribe])
    }

    /// The server's words for one that failed go on to say that they stay blocked.
    @Test func howAskingThemToStopWentIsSaid() {
        func words(_ asked: Unsubscribe?, _ standing: SenderStanding) -> String? {
            SenderWords.asked(mail(standing: standing, unsubscribe: asked))
        }
        let refusal = "They refused. They stay blocked."
        for standing in [SenderStanding.blocked, .letIn] {
            #expect(words(nil, standing) == nil)
            #expect(words(asked(.working), standing) == "Unsubscribing…")
            #expect(words(asked(.done), standing) == "Unsubscribed")
            let page = asked(.needsPerson, url: "https://weeklybuild.example/leave", detail: refusal)
            #expect(words(page, standing) == "Their page is left to open")
        }
        for failed in [asked(.failed, detail: refusal), asked(.needsPerson, detail: refusal)] {
            #expect(words(failed, .blocked) == refusal)
            #expect(words(failed, .letIn) == nil && words(failed, .new) == nil)
        }
    }

    @Test func eachOfferSaysHowManyItIsAbout() {
        let many = mail(91, open: 3, unread: 2)
        #expect(
            SenderOffer.allCases.map { $0.title(for: many) } == [
                "Let in", "Archive all 3", "Mark all as read", "Move all 91 to Trash", "Block", "Unsubscribe",
            ])
        let one = mail(1, open: 1, unread: 1, standing: .blocked)
        #expect(
            SenderOffer.allCases.map { $0.title(for: one) } == [
                "Unblock", "Archive 1 mail", "Mark 1 as read", "Move to Trash", "Block", "Unsubscribe",
            ])
    }

    @Test func throwingAwayAndUnsubscribingAskFirst() {
        for offer in [SenderOffer.letIn, .archive, .read, .block] {
            #expect(offer.question(for: mail(91, open: 3), name: "The Weekly Build") == nil)
        }
        #expect(
            SenderOffer.trash.question(for: mail(91, open: 3), name: "The Weekly Build")
                == SenderQuestion(
                    title: "Move all 91 mails from The Weekly Build to Trash?",
                    words: "The archived ones too. Undo brings them back; later, look in your mailbox's trash.",
                    button: "Move to Trash"))
        // None of them archived: nothing out of sight goes along.
        #expect(
            SenderOffer.trash.question(for: mail(3, open: 3), name: "The Weekly Build")?.words
                == "Undo brings them back; later, look in your mailbox's trash.")
        for open in [0, 1] {
            #expect(
                SenderOffer.trash.question(for: mail(1, open: open), name: "The Weekly Build")
                    == SenderQuestion(
                        title: "Move the mail from The Weekly Build to Trash?",
                        words: "Undo brings it back; later, look in your mailbox's trash.", button: "Move to Trash"))
        }
        // A name of many words, or of several lines, can't fill the dialog.
        let long = "The Fernhill Independent Booksellers\nAssociation of the North"
        #expect(
            SenderOffer.trash.question(for: mail(2), name: long)?.title
                == "Move all 2 mails from The Fernhill Independent Booksellers As… to Trash?")
        // The same words as a mail's own way to unsubscribe.
        let unsubscribe = SwipeQuestion.unsubscribe
        #expect(
            SenderOffer.unsubscribe.question(for: mail(2), name: "The Weekly Build")
                == SenderQuestion(
                    title: unsubscribe.title("The Weekly Build"), words: unsubscribe.words, button: unsubscribe.button)
        )
    }

    // MARK: The rows

    private func words(_ change: (inout MailThread) -> Void) throws -> SenderRowWords {
        var thread = MailThread(
            id: "thr_x", inboxId: "inb_northwind", subject: "Feedback on\nthe homepage", snippet: "Hi, a few\nthings",
            participants: [Address(name: "Maya Kim", email: "maya@studio.example")], lastMessageAt: Self.now,
            category: .conversation, sender: "maya@studio.example")
        change(&thread)
        return SenderRowWords(
            thread, inbox: nil, now: Self.now, timeZone: Self.utc, locale: Locale(identifier: "en_GB"))
    }

    @Test func aRowHasTheMailsOwnWords() throws {
        #expect(try words { _ in }.title == "Feedback on the homepage")
        #expect(try words { _ in }.subtitle == "Hi, a few things")
        #expect(try words { $0.summary = "Maya likes it.\nTwo changes" }.subtitle == "Maya likes it. Two changes")
        let bare = try words { ($0.subject, $0.snippet) = ("", "") }
        #expect(bare.title == "(no subject)" && bare.subtitle.isEmpty)
    }

    @Test func aRowSaysWhereItIsOnceItIsInNoList() throws {
        #expect(try words { $0.done = true }.subtitle == "Archived · Hi, a few things")
        #expect(
            try words { $0.comeBackAt = Self.now.addingTimeInterval(3_600) }.subtitle == "Snoozed · Hi, a few things")
        // Back already.
        #expect(try words { $0.comeBackAt = Self.now.addingTimeInterval(-60) }.subtitle == "Hi, a few things")
        #expect(try words { $0.stack = .replyLater }.subtitle == "To reply · Hi, a few things")
        #expect(try words { $0.stack = .setAside }.subtitle == "Pinned · Hi, a few things")
        #expect(try words { ($0.done, $0.snippet) = (true, "") }.subtitle == "Archived")
    }

    /// A receipt's money and a notification's status are what its row says in Receipts and in Updates.
    @Test func aReceiptAndAnUpdateHaveTheirOwnListsWords() throws {
        let data = SampleData.bundled
        for id in ["thr_1", "thr_21"] {
            let thread = try #require(data.threads.first { $0.id == id })
            let own = RailList.words(
                for: thread, inbox: nil, today: CalendarDay(data.now, in: Self.utc), twelveHour: false,
                timeZone: Self.utc, locale: Locale(identifier: "en_GB"))
            let row = SenderRowWords(
                thread, inbox: nil, now: data.now, timeZone: Self.utc, locale: Locale(identifier: "en_GB"))
            #expect(row.title == own?.title ?? HomeWords.oneLine(thread.subject))
        }
        #expect(data.threads.contains { PaymentWords($0, locale: Locale(identifier: "en_GB")) != nil })
    }

    // MARK: The way there

    @Test func aMailLeadsToItsSender() throws {
        var thread = MailThread(
            id: "thr_x", inboxId: "inb_northwind", subject: "Hi",
            participants: [
                Address(name: "Armand", email: "armand@northwind.example"),
                Address(name: "Maya Kim", email: "Maya@Studio.example"),
            ], lastMessageAt: Self.now, category: .conversation, sender: "Maya@Studio.example")
        let link = try #require(SenderLink(thread))
        #expect(link.key == SenderKey(inboxId: "inb_northwind", address: "maya@studio.example"))
        #expect(link.name == "Maya Kim" && link.title == "All mail from Maya Kim")
        // Nobody among its people has the sender's address: the address says who.
        thread.participants = []
        #expect(SenderLink(thread)?.name == "maya@studio.example")
        thread.participants = [
            Address(name: "Maya\nKim of the Northwind Trading Company", email: "maya@studio.example")
        ]
        #expect(SenderLink(thread)?.title == "All mail from Maya Kim of the Northwind T…")
        // Only the mailbox's own mail.
        thread.sender = nil
        #expect(SenderLink(thread) == nil)
    }
}
