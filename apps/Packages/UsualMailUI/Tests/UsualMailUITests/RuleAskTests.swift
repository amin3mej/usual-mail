import Foundation
import SwiftUI
import Testing

@testable import UsualMailKit
@testable import UsualMailUI

/// Which rules a mail's menus offer to make or change (`RuleAsk`), and what follows from saving one.
@MainActor
struct RuleAskTests {
    private func thread(_ id: String, in store: MailStore) async throws -> MailThread {
        try #require(await store.currentThread(id: id))
    }

    private func sender(_ mail: MailThread) throws -> SenderLink { try #require(SenderLink(mail)) }

    @Test func anyMailOffersOneForItsSender() async throws {
        let store = try await heldStore()
        let mail = try await thread("thr_1", in: store)
        let asks = RuleAsk.offers(for: mail, in: store)
        #expect(asks == [.new(try sender(mail), mail: mail)])
        #expect(asks.map(\.title) == ["Always do this for this sender…"])
        let form = asks[0].form(in: store)
        #expect(form.whose == RuleMatch(from: "dana@lumen.example") && form.name == "Dana Whitfield")
        #expect(form.rule == nil && form.mailID == "thr_1" && form.inboxId == "inb_northwind")
    }

    /// The sheet is another one for another sender, and for the same one in another inbox.
    @Test func eachIsItsOwn() throws {
        func ask(_ inbox: String, _ address: String) throws -> RuleAsk {
            var mail = try #require(SampleData.bundled.threads.first { $0.id == "thr_1" })
            (mail.inboxId, mail.sender) = (inbox, address)
            return .new(try sender(mail), mail: nil)
        }
        let asks = [
            try ask("inb_northwind", "dana@lumen.example"), try ask("inb_northwind", "ines@lumen.example"),
            try ask("inb_harbor", "dana@lumen.example"),
        ]
        #expect(Set(asks.map(\.id)).count == 3)
    }

    @Test func aMailARuleSortedOffersThatRuleFirst() async throws {
        let store = try await heldStore()
        var mail = try await thread("thr_4", in: store)
        let rule = try #require(store.lists.rules(inbox: "inb_northwind").first { $0.id == "rul_2" })
        let asks = RuleAsk.offers(for: mail, in: store)
        #expect(asks == [.change(rule, mail: mail), .new(try sender(mail), mail: mail)])
        #expect(asks.first?.title == "Change this rule…" && Set(asks.map(\.id)).count == 2)
        let form = asks[0].form(in: store)
        #expect(form.rule == rule && form.mailID == "thr_4")
        // Gone since: only a new one.
        mail.categorizedByActor = .rule(ruleId: "rul_gone")
        #expect(RuleAsk.offers(for: mail, in: store) == [.new(try sender(mail), mail: mail)])
    }

    /// A new one for them would take its place, which is changing it.
    @Test func aRuleForExactlyThatSenderIsOfferedAlone() async throws {
        var data = SampleData.bundled
        let index = try #require(data.rules.firstIndex { $0.id == "rul_2" })
        data.rules[index].match = RuleMatch(from: "issue@weeklybuild.example")
        let store = try await heldStore(data)
        let mail = try await thread("thr_4", in: store)
        #expect(RuleAsk.offers(for: mail, in: store) == [.change(data.rules[index], mail: mail)])
        // With words of its own for the subject it is for some of their mail only.
        data.rules[index].match.subjectContains = "issue"
        let other = try await heldStore(data)
        #expect(RuleAsk.offers(for: mail, in: other).count == 2)
    }

    @Test func noneForSomebodyWhoWaitsOrForTheInboxsOwnMail() async throws {
        let store = try await heldStore()
        let screened = try await thread("thr_5", in: store)
        try #require(screened.screened)
        #expect(RuleAsk.offers(for: screened, in: store).isEmpty)
        let own = try await thread("thr_32", in: store)
        #expect(RuleAsk.offers(for: own, in: store).isEmpty)
    }

    @Test func anOlderServerOffersNone() async throws {
        let store = try await heldStore()
        var offered: [Bool] = []
        func window() -> ClickedWindow {
            ClickedWindow(
                OffersProbe { offered.append($0) }.modifier(RulesInWindow(nav: .constant(Navigation())))
                    .environment(store), width: 100, height: 100)
        }
        let old = window()
        old.close()
        store.serverInfo = ServerInfo(name: "usual-mail", version: "0.4.0", apiVersion: 1, ruleMatches: true)
        let new = window()
        defer { new.close() }
        #expect(offered == [false, true])
    }

    // MARK: Saved

    @Test func savedItGoesBackFromTheMailItTookAway() async throws {
        let store = try await heldStore()
        let mail = try await thread("thr_1", in: store)
        let form = RuleAsk.new(try sender(mail), mail: mail).form(in: store)
        form.place = .archive
        #expect(RulesInWindow.goesBack(after: form, reading: "thr_1"))
        // Not from another one, nor from a list.
        #expect(!RulesInWindow.goesBack(after: form, reading: "thr_2"))
        #expect(!RulesInWindow.goesBack(after: form, reading: nil))
        form.place = .pinned
        #expect(!RulesInWindow.goesBack(after: form, reading: "thr_1"))
        // Made from the sender's page.
        let page = RuleAsk.new(try sender(mail), mail: nil).form(in: store)
        page.place = .archive
        #expect(!RulesInWindow.goesBack(after: page, reading: nil))
    }

    // MARK: At launch

    @Test func theLaunchOptionOpensOne() async throws {
        let store = try await heldStore()
        func ask(_ rule: String?, thread: String? = nil) -> RuleAsk? {
            LaunchOptions { ["UsualMailRule": rule, "UsualMailThread": thread][$0] ?? nil }.rule(in: store)
        }
        let mail = try await thread("thr_1", in: store)
        #expect(ask("new", thread: "thr_1") == .new(try sender(mail), mail: mail))
        #expect(ask("new") == nil && ask(nil, thread: "thr_1") == nil && ask("rul_gone") == nil)
        let rule = try #require(store.lists.rules(inbox: "inb_harbor").first)
        #expect(ask(rule.id) == .change(rule, mail: nil))
        #expect(ask(rule.id, thread: "thr_1") == .change(rule, mail: mail))
    }
}

/// Says whether its window makes rules, as it appears.
private struct OffersProbe: View {
    let says: (Bool) -> Void
    @Environment(\.openRule) private var openRule

    var body: some View {
        Color.clear.onAppear { says(openRule != nil) }
    }
}
