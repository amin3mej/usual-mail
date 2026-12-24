import AppKit
import Foundation
import SwiftUI
import Testing
import UsualMailKit

@testable import UsualMailUI

/// To reply with its lists of answers owed (docs/contract-answers.md; the owner's order of 2026-12-23): the page's
/// sections and rows, how long each has waited, what its button opens, and "No reply needed" in every place it is said.
@MainActor
struct ToReplyTests {
    private let sample = SampleData.bundled
    private let berlin = TimeZone(identifier: "Europe/Berlin")!

    private func time(_ text: String) -> Date { MailJSON.parseTime(text)! }

    private func shown(_ store: MailStore, inbox: String? = nil) -> [String: [String]] {
        Dictionary(
            uniqueKeysWithValues: ToReplyList(store.lists, inbox: inbox).sections.map { ($0.title, $0.rows.map(\.id)) })
    }

    @Test func whatThePersonPutHereThenWhoWaitsOnWhom() async throws {
        let store = try await MailStore.sample()
        let list = ToReplyList(store.lists, inbox: nil)
        #expect(list.sections.map(\.title) == ["Reply later", "You owe a reply", "They owe you a reply"])
        #expect(list.sections.map { $0.rows.map(\.id) } == [["thr_7"], ["thr_16"], ["thr_33", "thr_32"]])
        #expect(list.sections.map { $0.rows.map(\.side) } == [[nil], [.you], [.them, .them]])
        #expect(shown(store, inbox: "inb_harbor") == ["Reply later": ["thr_7"], "They owe you a reply": ["thr_32"]])
        // An inbox with none of them, and no mail at all.
        #expect(ToReplyList(store.lists, inbox: "inb_personal").sections.isEmpty)
        #expect(ToReplyList(MailLists(), inbox: nil).sections.isEmpty)
        // The rail says as many as the page shows.
        #expect(RailCount.count(.toReply, in: store.counts) == list.sections.flatMap(\.rows).count)
    }

    @Test func aMailPutHereShowsOnce() async throws {
        let store = try await MailStore.sample(keepsActions: true)
        await store.perform(.stack(.replyLater), on: ["thr_16"])
        #expect(shown(store) == ["Reply later": ["thr_7", "thr_16"], "They owe you a reply": ["thr_33", "thr_32"]])
        await store.undoLastAction()
        #expect(shown(store)["You owe a reply"] == ["thr_16"])
    }

    @Test func noReplyNeededTakesARowOffUntilUndone() async throws {
        let store = try await MailStore.sample(keepsActions: true)
        await store.perform(.noAnswer, on: ["thr_33"])
        #expect(shown(store)["They owe you a reply"] == ["thr_32"])
        #expect(ActionWords.done(.noAnswer) == "No reply needed.")
        await store.undoLastAction()
        #expect(shown(store)["They owe you a reply"] == ["thr_33", "thr_32"])
        // Done answers for the person, not for the others.
        await store.perform(.done, on: ["thr_16"])
        #expect(shown(store)["You owe a reply"] == nil)
        #expect(shown(store)["They owe you a reply"] == ["thr_33", "thr_32"])
    }

    @Test func whatWaitsForThePersonIsAnsweredOneByOneInThePagesOrder() async throws {
        let store = try await MailStore.sample(keepsActions: true)
        func mine(_ inbox: String? = nil) -> [ReplySession.Item] {
            ToReplyList(store.lists, inbox: inbox).mine(in: store)
        }
        // Not what the others owe.
        #expect(
            mine() == [
                ReplySession.Item(threadId: "thr_7", owed: false), ReplySession.Item(threadId: "thr_16", owed: true),
            ])
        #expect(mine("inb_harbor").map(\.threadId) == ["thr_7"])
        // Nor from an inbox that can't send now, or from someone who still waits in Screening.
        var harbor = try #require(store.lists.inbox(id: "inb_harbor"))
        harbor.status = .paused
        harbor.version += 1
        await store.receive(.inboxChanged(harbor))
        #expect(mine().map(\.threadId) == ["thr_16"])
        var brand = try #require(store.lists.thread(id: "thr_16"))
        brand.screened = true
        brand.version += 1
        await store.receive(.threadChanged(brand))
        #expect(mine().isEmpty)
    }

    @Test func howLongItHasWaitedInTheDaysOfTheCalendar() {
        func waited(_ since: String, _ now: String = "2026-11-16T09:30:00Z") -> String {
            OwedWords.waited(since: time(since), now: time(now), timeZone: berlin)
        }
        #expect(waited("2026-11-05T10:20:00Z") == "11 days")
        #expect(waited("2026-11-13T15:00:00Z") == "3 days")
        // Two nights, whatever the hours: Saturday 23:30 in Berlin to Monday morning.
        #expect(waited("2026-11-14T22:30:00Z") == "2 days")
        #expect(waited("2026-11-15T09:00:00Z") == "1 day")
        // The server's day may turn before the person's.
        #expect(waited("2026-11-16T01:00:00Z") == "1 day")
    }

    @Test func replyAnswersThemAndANudgeOnesOwnMail() {
        #expect(OwedWords.reply(.you) == "Reply" && OwedWords.reply(.them) == "Nudge")
        #expect(OwedActions.target(threadID: "thr_16", side: .you) == .reply(threadId: "thr_16"))
        #expect(OwedActions.target(threadID: "thr_33", side: .them) == .nudge(threadId: "thr_33"))
    }

    @Test func aRowNamesWhomItWaitsFor() async throws {
        let store = try await MailStore.sample()
        let nudged = try #require(store.lists.thread(id: "thr_32"))
        var harbor = try #require(store.lists.inbox(id: "inb_harbor"))
        #expect(HomeWords.line(for: nudged, inbox: harbor).hasPrefix("Nils Brandt - "))
        // Written from another of the inbox's addresses, which isn't who it waits for.
        var fromOrders = nudged
        fromOrders.participants[0] = Address(name: "Harbor & Pine Orders", email: "Orders@harborpine.example")
        #expect(HomeWords.shownSender(of: fromOrders, inbox: harbor).name == "Nils Brandt")
        // A server that doesn't say how the inbox sends: its own address, case aside.
        harbor.sending = nil
        harbor.address = "Founder@HarborPine.example"
        #expect(HomeWords.shownSender(of: nudged, inbox: harbor).name == "Nils Brandt")
    }

    @Test func theMenuOffersItWhileAnAnswerIsOwed() async throws {
        let store = try await MailStore.sample()
        let choice = RowMenu.Item.act("No reply needed", .noAnswer)
        for id in ["thr_16", "thr_32"] {
            let thread = try #require(store.lists.thread(id: id))
            #expect(RowMenu.items(for: thread, now: store.now).contains(choice))
            #expect(!RowMenu.items(for: thread.applying(.noAnswer), now: store.now).contains(choice))
        }
        let plain = try #require(store.lists.thread(id: "thr_1"))
        #expect(!RowMenu.items(for: plain, now: store.now).contains(choice))
    }

    @Test func onlyMailTheAISummarizesCountsAsWaitingForASummary() async throws {
        let store = try await MailStore.sample()
        // The two the others owe are done: their mail never goes to the AI, so they wait for nothing.
        #expect(ToReplyList(store.lists, inbox: nil).summarized.map(\.id) == ["thr_7", "thr_16"])
    }

    @Test func theReplyButtonShowsOnlyWhereOneCanWrite() async throws {
        let store = try await MailStore.sample()
        func width(_ compose: ComposeAction?, _ side: AnswerOwedBy = .them) -> CGFloat {
            NSHostingView(
                rootView: OwedActions(threadID: "thr_33", side: side).environment(store)
                    .environment(\.compose, compose)
            ).fittingSize.width
        }
        // Its check alone, on an older server or an inbox nothing can be sent from.
        #expect(width(nil) > 0 && width(nil) < 40)
        #expect(width(ComposeAction { _ in }) > width(nil) + 40)
        // As wide on either list, so the days line up.
        #expect(width(ComposeAction { _ in }, .you) == width(ComposeAction { _ in }))
    }
}
