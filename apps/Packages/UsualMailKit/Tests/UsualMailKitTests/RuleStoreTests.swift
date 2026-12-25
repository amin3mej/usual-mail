import Foundation
import Testing

@testable import UsualMailKit

/// Keeping a rule and sorting the mail already here by it, all of it one step of undo (`MailStore.keepRule`).
@MainActor
struct RuleStoreTests {
    private static let bulk = SampleData.bulkSender
    private static let match = RuleMatch(from: bulk.address)

    private func draft(_ then: ActionInput..., match: RuleMatch = match) -> RuleDraft {
        RuleDraft(inboxId: Self.bulk.inboxId, text: "Mail from Bulk Offers is sorted", match: match, then: then)
    }

    private func rules(_ store: MailStore) -> [Rule] { store.lists.rules(inbox: Self.bulk.inboxId) }

    /// The server's events about what it did last.
    private func hear(_ server: SampleServer, _ store: MailStore) async throws {
        let batch = try #require(server.data.actions.last?.batch)
        await store.receive(server.events(of: batch))
    }

    @Test func rulesAreMadeOnlyWhereTheServerCountsTheirMail() async throws {
        #expect(try await filledStore(SampleServer(bulk: true)).makesRules)
        #expect(try await !filledStore(SampleServer()).makesRules)
        // A visitor's sample has no server.
        #expect(try await !MailStore.sample().makesRules)
    }

    @Test func aRuleIsKeptAndSortsTheMailAskedFor() async throws {
        let server = SampleServer(SampleData.many(4), bulk: true)
        let store = try await filledStore(server)
        #expect(await store.keepRule(draft(.done), sorting: ["many_2"]))
        let made = try #require(rules(store).last)
        #expect(made.match == Self.match && made.then == [.done] && made.isOwn && made.hits == 1)
        #expect(
            server.bodies("POST /v1/inboxes/inb_northwind/rules") == [
                json(
                    #"""
                    {"text":"Mail from Bulk Offers is sorted","match":{"from":"offers@bulk.example"},"then":[{"kind":"done"}]}
                    """#)
            ])
        #expect(server.bodies("POST /v1/rules/\(made.id)/apply") == [json(#"{"threadIds":["many_2"]}"#)])
        // The mails themselves come as events.
        try await hear(server, store)
        #expect(store.offers == ["many_1", "many_3", "many_4"])
        let last = try #require(store.lastAction)
        #expect(last.count == 1 && last.rule?.rule == made && last.rule?.former == nil && last.rule?.replaced == [])
    }

    @Test func undoPutsTheMailBackAndTakesTheRuleAway() async throws {
        let server = SampleServer(SampleData.many(4), bulk: true)
        let store = try await filledStore(server)
        let before = rules(store)
        #expect(await store.keepRule(draft(.categorize(.receipt), .read, .done), sorting: ["many_1"], all: true))
        let rule = try #require(rules(store).last)
        #expect(
            server.bodies("POST /v1/rules/\(rule.id)/apply") == [json(#"{"threadIds":["many_1"],"all":true}"#)])
        try await hear(server, store)
        #expect(store.offers.isEmpty && store.lastAction?.count == 4)
        let batch = try #require(server.data.actions.last?.batch)

        #expect(await store.undoNewest() == .action)
        await store.receive(server.events(of: batch))
        #expect(store.offers.count == 4)
        #expect(rules(store) == before && server.data.rules.map(\.id) == ["rul_1", "rul_2", "rul_3", "rul_4"])
        #expect(server.data.threads.filter { $0.id.hasPrefix("many_") }.allSatisfy { $0.unread && !$0.done })
        let step = try #require(store.undoneStep)
        #expect(step.outcome == .undone && step.subject == rule.text && step.count == 4 && step.left == 0)
        #expect(await store.undoNewest() == .nothing)
    }

    @Test func aRuleWithoutMailToSortIsAStepToo() async throws {
        let server = SampleServer(SampleData.many(2), bulk: true)
        let store = try await filledStore(server)
        #expect(await store.keepRule(draft(.done)))
        #expect(!server.requests.contains { $0.url?.lastPathComponent == "apply" })
        #expect(store.lastAction?.rule?.batch == nil && store.lastAction?.count == 0)
        #expect(rules(store).count == 3)
        await store.undoLastAction()
        #expect(rules(store).count == 2)
        #expect(!server.requests.contains { $0.url?.path == "/v1/actions/undo" })
    }

    @Test func aChangedRuleGoesBackToWhatItWas() async throws {
        let server = SampleServer(bulk: true)
        let store = try await filledStore(server)
        let former = try #require(rules(store).first { $0.id == "rul_2" })
        let changed = RuleDraft(
            inboxId: former.inboxId, text: "The Weekly Build is archived", match: former.match, then: [.done])
        #expect(await store.keepRule(changed, changing: former))
        #expect(
            server.requests.last?.jsonBody
                == json(
                    #"""
                    {"text":"The Weekly Build is archived","match":{"listId":"weekly-build.weeklybuild.example"},
                     "then":[{"kind":"done"}]}
                    """#))
        #expect(rules(store).first { $0.id == "rul_2" }?.then == [.done])
        #expect(store.lastAction?.rule?.former == former)

        await store.undoLastAction()
        let back = try #require(rules(store).first { $0.id == "rul_2" })
        #expect(back.text == former.text && back.then == former.then && back.enabled && rules(store).count == 2)
        #expect(server.data.rules.first { $0.id == "rul_2" }?.then == former.then)
    }

    @Test func anAgentsSuggestionIsAcceptedByChangingItAndOffAgainAfterwards() async throws {
        let server = SampleServer(bulk: true)
        let store = try await filledStore(server)
        let suggestion = try #require(store.lists.rules(inbox: "inb_personal").first { $0.id == "rul_4" })
        #expect(suggestion.isSuggestion && !suggestion.isOwn)
        let draft = RuleDraft(
            inboxId: "inb_personal", text: suggestion.text, match: suggestion.match, then: suggestion.then)
        #expect(await store.keepRule(draft, changing: suggestion))
        // It is still the agent's, but no suggestion any more.
        let accepted = try #require(store.lists.rules(inbox: "inb_personal").first)
        #expect(accepted.enabled && !accepted.isSuggestion && !accepted.isOwn)
        await store.undoLastAction()
        #expect(store.lists.rules(inbox: "inb_personal").first?.enabled == false)
    }

    @Test func aRuleOfThePersonsThatIsOffStaysOff() async throws {
        let server = SampleServer(SampleData.many(2), bulk: true)
        let store = try await filledStore(server)
        #expect(await store.keepRule(draft(.done)))
        let rule = try #require(rules(store).last)
        #expect(await store.setRule(rule, enabled: false) == nil)
        let off = try #require(rules(store).last)
        #expect(await store.keepRule(draft(.read), changing: off, sorting: ["many_1"], all: true))
        #expect(rules(store).last?.enabled == false && rules(store).last?.then == [.read])
        // A rule that is off sorts nothing.
        #expect(!server.requests.contains { $0.url?.lastPathComponent == "apply" })
    }

    @Test func itTakesThePlaceOfThePersonsOtherRulesForTheSameMail() async throws {
        let server = SampleServer(SampleData.many(2), bulk: true)
        let store = try await filledStore(server)
        #expect(await store.keepRule(draft(.read)))
        let first = try #require(rules(store).last)
        // Neither an agent's, nor one that is off, nor one for other mail makes room.
        let agents = Rule(
            id: "rul_a", inboxId: Self.bulk.inboxId, text: "An agent's", match: Self.match, then: [.done],
            source: .agent, createdBy: .agent(agentId: "dev_agent_1", name: "Hermes"), createdAt: Date(at: 1))
        var off = agents
        (off.id, off.source, off.enabled) = ("rul_b", .person, false)
        var other = agents
        (other.id, other.source, other.match) = ("rul_c", .person, RuleMatch(domain: "bulk.example"))
        server.state.withLock { $0.data.rules += [agents, off, other] }
        await store.receive([agents, off, other].map(MailEvent.ruleChanged))

        #expect(await store.keepRule(draft(.done)))
        let second = try #require(store.lastAction?.rule)
        #expect(second.replaced == [first])
        #expect(!rules(store).contains(first) && !server.data.rules.contains { $0.id == first.id })
        #expect(Set(rules(store).map(\.id)).isSuperset(of: ["rul_a", "rul_b", "rul_c", second.rule.id]))

        // Taken back, the one before is there again.
        await store.undoLastAction()
        let back = try #require(rules(store).last)
        #expect(back.text == first.text && back.then == [.read] && back.match == Self.match && back.enabled)
        #expect(!rules(store).contains { $0.id == second.rule.id })
    }

    @Test func oneThatCouldNotBeDeletedStaysAndIsNotMadeAgain() async throws {
        let server = SampleServer(SampleData.many(2), bulk: true)
        let store = try await filledStore(server)
        #expect(await store.keepRule(draft(.read)))
        let first = try #require(rules(store).last)
        server.failOnce("DELETE /v1/rules/\(first.id)", with: .noConnection)
        #expect(await store.keepRule(draft(.done)))
        let second = try #require(store.lastAction?.rule)
        #expect(second.replaced.isEmpty && rules(store).contains(first))
        await store.undoLastAction()
        #expect(rules(store).filter { $0.match == Self.match } == [first])
    }

    @Test func aRefusedRuleSortsNothingAndIsNoStep() async throws {
        let server = SampleServer(SampleData.many(2), bulk: true)
        let store = try await filledStore(server)
        server.failOnce(
            "POST /v1/inboxes/inb_northwind/rules", with: .error("invalid", "A rule needs a match", status: 400))
        #expect(await store.keepRule(draft(.done), sorting: ["many_1"], all: true) == false)
        #expect(store.problem?.message == "A rule needs a match")
        #expect(store.lastAction == nil && rules(store).count == 2)
        #expect(await store.undoNewest() == .nothing)
        #expect(!server.requests.contains { $0.url?.lastPathComponent == "apply" })
    }

    @Test func whenOnlyTheSortingFailsTheRuleIsKeptAndTheStripSaysSo() async throws {
        let server = SampleServer(SampleData.many(2), bulk: true)
        let store = try await filledStore(server)
        server.failOnce("POST /v1/rules/rul_101/apply", with: .noConnection)
        #expect(await store.keepRule(draft(.read, .done), sorting: ["many_1"], all: true))
        #expect(rules(store).last?.id == "rul_101")
        let refused = try #require(store.refusedAsk)
        #expect(refused.byRule && refused.reason == .offline)
        #expect(store.lastAction?.rule?.batch == nil && store.lastAction?.count == 0)
        // The rule can still be taken back.
        await store.undoLastAction()
        #expect(rules(store).count == 2)
    }

    @Test func itGoesWithoutTheMailTheServerForgot() async throws {
        let server = SampleServer(SampleData.many(3), bulk: true)
        let store = try await filledStore(server)
        #expect(await store.keepRule(draft(.done), all: true))
        server.failOnce("POST /v1/actions/undo", with: .error("not_found", "No such batch", status: 404))
        #expect(await store.undoNewest() == .action)
        #expect(store.undoneStep?.outcome == .undone && store.undoneStep?.count == 0 && store.problem == nil)
        #expect(rules(store).count == 2)
        #expect(await store.undoNewest() == .nothing)
    }

    @Test func undoThatFailsGoesOnWhereItStopped() async throws {
        let server = SampleServer(SampleData.many(3), bulk: true)
        let store = try await filledStore(server)
        #expect(await store.keepRule(draft(.done), all: true))
        let kept = try #require(store.lastAction?.rule)
        try await hear(server, store)

        // The server can't be reached: everything stays, to be tried again.
        server.failOnce("POST /v1/actions/undo", with: .noConnection)
        #expect(await store.undoNewest() == .action)
        #expect(store.undoneStep?.outcome == .failed && store.undoneStep?.subject == kept.rule.text)
        #expect(rules(store).last?.id == kept.rule.id && store.offers.isEmpty)

        // The mail goes back, but the rule can't be deleted.
        server.failOnce("DELETE /v1/rules/\(kept.rule.id)", with: .noConnection)
        #expect(await store.undoNewest() == .action)
        #expect(store.undoneStep?.outcome == .failed)
        await store.receive(server.events(of: try #require(kept.batch)))
        #expect(store.offers.count == 3 && rules(store).last?.id == kept.rule.id)

        let asked = server.asked("POST /v1/actions/undo")
        #expect(await store.undoNewest() == .action)
        #expect(store.undoneStep?.outcome == .undone && store.undoneStep?.count == 3)
        #expect(server.asked("POST /v1/actions/undo") == asked)
        #expect(rules(store).count == 2)
        #expect(await store.undoNewest() == .nothing)
    }

    @Test func mailChangedSinceStaysAndIsCounted() async throws {
        let server = SampleServer(SampleData.many(3), bulk: true)
        let store = try await filledStore(server)
        #expect(await store.keepRule(draft(.done), all: true))
        server.state.withLock { $0.changedSince = ["many_2"] }
        #expect(await store.undoNewest() == .action)
        #expect(store.undoneStep?.outcome == .undone && store.undoneStep?.left == 1)
        #expect(rules(store).count == 2)
    }

    @Test func aRuleDeletedElsewhereIsNoFailure() async throws {
        let server = SampleServer(bulk: true)
        let store = try await filledStore(server)
        // One made, then one changed; both gone on another device before they are taken back.
        #expect(await store.keepRule(draft(.done)))
        let former = try #require(rules(store).first { $0.id == "rul_2" })
        let changed = RuleDraft(inboxId: former.inboxId, text: "Archived", match: former.match, then: [.done])
        #expect(await store.keepRule(changed, changing: former))
        server.state.withLock { $0.data.rules = [] }
        #expect(await store.undoNewest() == .action)
        #expect(store.undoneStep?.outcome == .undone)
        #expect(await store.undoNewest() == .action)
        #expect(store.undoneStep?.outcome == .undone && store.problem == nil)
    }

    @Test func theMailboxsRefusalOfItsSortingIsTold() async throws {
        let server = SampleServer(SampleData.many(2), bulk: true)
        let store = try await filledStore(server)
        #expect(await store.keepRule(draft(.read, .done), all: true))
        let records = server.data.actions.suffix(4)
        // The mailbox takes neither: each mail has two records.
        let refused = records.map { record in
            var record = record
            (record.state, record.undoable, record.error) = (.failed, false, "The mailbox is full.")
            record.version += 1
            return record
        }
        await store.receive(refused.map(MailEvent.actionRecorded))
        let told = try #require(store.refusedAsk)
        #expect(told.byRule && told.reason == .mailbox("The mailbox is full."))
        // The rule stands, and can still be taken back.
        #expect(store.lastAction?.rule != nil)
    }

    @Test func theNewestOwnRuleForTheSameMailIsTheOneThatCounts() async throws {
        let server = SampleServer(bulk: true)
        let store = try await filledStore(server)
        #expect(store.ownRule(for: Self.match, in: Self.bulk.inboxId) == nil)
        func rule(_ id: String, _ source: RuleSource, enabled: Bool = true, at: Double) -> MailEvent {
            .ruleChanged(
                Rule(
                    id: id, inboxId: Self.bulk.inboxId, text: id, match: Self.match, then: [.done], source: source,
                    enabled: enabled, createdBy: .person(deviceId: "dev_test"), createdAt: Date(at: at)))
        }
        await store.receive([
            rule("rul_x", .person, at: 1), rule("rul_y", .correction, at: 2), rule("rul_z", .agent, at: 3),
            rule("rul_w", .person, enabled: false, at: 4),
        ])
        #expect(store.ownRule(for: Self.match, in: Self.bulk.inboxId)?.id == "rul_y")
        #expect(store.ownRule(for: Self.match, in: Self.bulk.inboxId, but: "rul_y")?.id == "rul_x")
        #expect(store.ownRule(for: Self.match, in: "inb_harbor") == nil)
    }
}

extension Date {
    /// `day` days into 2026.
    fileprivate init(at day: Double) { self = time("2026-01-01T00:00:00Z").addingTimeInterval(day * 86_400) }
}
