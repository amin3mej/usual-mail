import Foundation
import Testing

@testable import UsualMailKit
@testable import UsualMailUI

/// What can be done to several picked mails at once, and to which of them (`PickedMails`, and the menu for them).
@MainActor
struct PickedMailsTests {
    private static let now = SampleData.bundled.now
    private static var calendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        return calendar
    }

    private func mail(_ id: String, _ change: (inout MailThread) -> Void = { _ in }) -> MailThread {
        var thread = MailThread(
            id: id, inboxId: "inb_northwind", subject: "Feedback", lastMessageAt: Self.now, unread: true,
            category: .conversation, sender: "\(id)@studio.example")
        change(&thread)
        return thread
    }

    private func button(_ action: BarAction, _ mails: MailThread...) -> BarButton {
        PickedMails(mails).button(for: action, now: Self.now)
    }

    private func targets(_ action: ActionInput, _ mails: MailThread..., index: TaskRowIndex = .init()) -> [String] {
        PickedMails(mails).targets(of: action, index: index)
    }

    private func menu(_ mails: MailThread..., beside bar: Bool = false) -> [RowMenu.Item] {
        RowMenu.items(for: PickedMails(mails), beside: bar, now: Self.now, calendar: Self.calendar, tasks: true)
    }

    // MARK: The buttons

    @Test func theBarHasWhatEveryMailTakes() {
        #expect(PickedMails([mail("a"), mail("b")]).actions == [.read, .trash, .archive, .more])
        // Mail nobody has let in is about who sent it; one of the others among it, and it is sorted as any.
        let new = mail("new") { $0.screened = true }
        #expect(PickedMails([new, new]).actions == [.letIn, .block, .trash])
        #expect(PickedMails([new, mail("a")]).actions == [.read, .trash, .archive, .more])
        #expect(!PickedMails([]).isScreened)
    }

    @Test func theWayBackIsOfferedOnlyWhenItIsEveryOnes() {
        let (pinned, plain) = (mail("a") { $0.stack = .setAside }, mail("b"))
        #expect(button(.pin, pinned, pinned) == BarButton(title: "Unpin", input: .unstack, chosen: true))
        #expect(button(.pin, pinned, plain) == BarButton(title: "Pin", input: .stack(.setAside), chosen: false))
        #expect(button(.pin, plain, pinned) == BarButton(title: "Pin", input: .stack(.setAside), chosen: false))
        let done = mail("c") { $0.done = true }
        #expect(button(.archive, done, done).input == .notDone && button(.archive, done, plain).input == .done)
        let read = mail("d") { $0.unread = false }
        #expect(button(.read, read, read).input == .unread && button(.read, read, plain).input == .read)
        // With the picks gone from the list there is nothing to go back from.
        #expect(PickedMails([]).button(for: .archive, now: Self.now).input == .done)
    }

    // MARK: Which of them

    @Test func onlyWhatItChangesIsDone() {
        let (done, plain) = (mail("a") { $0.done = true }, mail("b"))
        #expect(targets(.done, done, plain) == ["b"])
        #expect(targets(.trash, done, plain) == ["a", "b"])
        #expect(targets(.read, mail("c") { $0.unread = false }, plain) == ["b"])
        // Nothing to change: asked for all the same, so something answers.
        #expect(targets(.done, done, done) == ["a", "a"])
    }

    @Test func aSenderIsLetInOrBlockedOnce() {
        let first = mail("a") { $0.sender = "maya@studio.example" }
        let again = mail("b") { $0.sender = "Maya@Studio.example" }
        let elsewhere = mail("c") { ($0.sender, $0.inboxId) = ("maya@studio.example", "inb_harbor") }
        let own = mail("d") { $0.sender = nil }
        for action in [ActionInput.allowSender, .blockSender] {
            #expect(targets(action, first, again, elsewhere, own) == ["a", "c"])
        }
        #expect(PickedMails([first, again, elsewhere, own]).senders == 2)
    }

    @Test func notATaskIsTheWholeTasksRows() async throws {
        let store = try await heldStore()
        let utc = TimeZone(identifier: "UTC")!
        let today = CalendarDay(store.now, in: utc)
        let index = TaskRowIndex(store.lists, today: today, now: store.now, tasks: true)
        func listed(_ ids: String...) throws -> PickedMails {
            PickedMails(try ids.map { try #require(store.lists.thread(id: $0)) })
        }
        // The appointment as it was moved to, and as it was first confirmed, are one row in Tasks.
        let both = try listed("thr_25", "thr_20", "thr_22")
        #expect(both.targets(of: .notTask, index: index) == ["thr_25", "thr_20", "thr_22"])
        #expect(try listed("thr_20").targets(of: .notTask, index: index) == ["thr_25", "thr_20"])
        // Offered when it is the same for all of them.
        #expect(both.task(index: index, today: today, tasks: true) == .notTask)
        #expect(try listed("thr_2", "thr_14").task(index: index, today: today, tasks: true) == .add)
        #expect(try listed("thr_2", "thr_22").task(index: index, today: today, tasks: true) == nil)
        #expect(both.task(index: index, today: today, tasks: false) == nil)
        #expect(PickedMails([]).task(index: index, today: today, tasks: true) == nil)
    }

    // MARK: The menu

    @Test func theMenuIsOneMailsWithoutWhatIsAboutOne() {
        let snooze = SnoozeChoice.choices(now: Self.now, calendar: Self.calendar).map {
            RowMenu.Item.act($0.title, $0.input)
        }
        let kinds: [(String, UsualMailKit.Category)] = [
            ("Conversation", .conversation), ("Newsletter", .newsletter), ("Receipt", .receipt), ("Invoice", .invoice),
            ("Update", .notification),
        ]
        let sorted: [RowMenu.Item] = [
            .act("Reply later", .stack(.replyLater)), .act("Pin", .stack(.setAside)), .menu("Snooze", snooze),
            .divider,
            .act("Add to Tasks", .task()), .divider,
            .menu("Move to", kinds.map { .pick($0.0, .categorize($0.1), current: $0.1 == .conversation) }), .divider,
        ]
        #expect(
            menu(mail("a"), mail("b"))
                == [.act("Mark as read", .read), .divider, .act("Archive", .done), .divider] + sorted + [
                    .act("Block senders", .blockSender, destructive: true),
                    .act("Move to Trash", .trash, destructive: true),
                ])
        // Beside the bar, without what its own buttons do.
        #expect(
            menu(mail("a"), mail("b"), beside: true)
                == sorted + [.act("Block senders", .blockSender, destructive: true)])
    }

    @Test func everyChoiceBesideTheBarHasItsIcon() {
        #expect(Icon(for: .stack(.replyLater)) == .toReply && Icon(for: .stack(.setAside)) == .pinned)
        let owed = mail("a") { $0.answerOwedBy = .you }
        let waiting = mail("b") { ($0.answerOwedBy, $0.comeBackAt) = (.them, Self.now.addingTimeInterval(86_400)) }
        let screened = mail("c") { $0.screened = true }
        for items in [
            menu(owed, owed, beside: true), menu(waiting, waiting, beside: true), menu(screened, beside: true),
        ] {
            for case .act(let title, let input, _) in items where input != .unstack {
                #expect(Icon(for: input) != nil, "\(title)")
            }
        }
    }

    @Test func theMenuFollowsWhatTheyAllAre() {
        let later = Self.now.addingTimeInterval(86_400)
        func waiting(_ id: String) -> MailThread { mail(id) { $0.comeBackAt = later } }
        #expect(menu(waiting("a"), waiting("b")).contains(.act("Unsnooze", .cancelComeBack)))
        #expect(!menu(waiting("a"), mail("b")).contains(.act("Unsnooze", .cancelComeBack)))
        func owed(_ id: String) -> MailThread { mail(id) { $0.answerOwedBy = .you } }
        #expect(menu(owed("a"), owed("b")).contains(.act("No reply needed", .noAnswer)))
        #expect(!menu(owed("a"), mail("b")).contains(.act("No reply needed", .noAnswer)))
        let news = mail("c") { $0.category = .newsletter }
        #expect(
            menu(news, mail("a")).contains { item in
                guard case .menu("Move to", let kinds) = item else { return false }
                return !kinds.contains { if case .pick(_, _, true) = $0 { true } else { false } }
            }, "none is where all of them are")
    }

    @Test func blockingNamesOneSenderOrMoreAndNobodyForOnesOwnMail() {
        func block(_ mails: MailThread...) -> String? {
            RowMenu.items(for: PickedMails(mails), now: Self.now, calendar: Self.calendar).lazy.compactMap {
                if case .act(let title, .blockSender, true) = $0 { title } else { nil }
            }.first
        }
        let same = mail("a") { $0.sender = "b@studio.example" }
        #expect(block(same, mail("b")) == "Block sender" && block(mail("a"), mail("b")) == "Block senders")
        let own = mail("d") { $0.sender = nil }
        #expect(block(own, own) == nil && block(own, mail("a")) == "Block sender")
    }

    @Test func whatIsScreenedIsLetInOrBlocked() {
        let new = mail("new") { $0.screened = true }
        let items: [RowMenu.Item] = [
            .act("Let in", .allowSender), .act("Block", .blockSender, destructive: true), .divider,
            .act("Move to Trash", .trash, destructive: true),
        ]
        #expect(menu(new, new) == items && menu(new, new, beside: true) == items)
    }
}
