import Foundation
import Testing

@testable import UsualMailKit

/// Making or changing a rule in the apps (`RuleForm`).
@MainActor
struct RuleFormTests {
    private static let bulk = SampleData.bulkSender
    private static let from = RuleMatch(from: bulk.address)
    private static let atDomain = RuleMatch(domain: "bulk.example")
    private static let matches = "GET /v1/inboxes/inb_northwind/rules/matches"

    private func form(_ store: MailStore, from id: String? = "many_1") async throws -> RuleForm {
        var mail: MailThread?
        if let id { mail = await store.currentThread(id: id) }
        return RuleForm(for: Self.bulk, name: "Bulk Offers", mail: mail, in: store)
    }

    private func rule(_ id: String, in store: MailStore) throws -> Rule {
        try #require(store.lists.inboxes.flatMap { store.lists.rules(inbox: $0.id) }.first { $0.id == id })
    }

    // MARK: What it starts with

    @Test func aNewRuleIsForTheSenderAndDoesNothingYet() async throws {
        let store = try await filledStore(SampleServer(SampleData.many(3), bulk: true))
        let form = try await form(store)
        #expect(form.match == Self.from && form.choices == [Self.from] && form.rule == nil)
        #expect(form.category == nil && form.place == .asUsual && !form.marksRead && form.task == .asUsual)
        #expect(form.sentence == nil && !form.canSave && !form.sortsPresent)
        form.place = .archive
        #expect(form.sentence == "Mail from Bulk Offers (offers@bulk.example) is archived" && form.canSave)
    }

    @Test func aCategoryThePersonChoseIsWhatTheyMean() async throws {
        let server = SampleServer(SampleData.many(3), bulk: true)
        let store = try await filledStore(server)
        await store.perform(.categorize(.receipt), on: ["many_2"])
        #expect(try await form(store, from: "many_2").category == .receipt)
        #expect(try await form(store, from: "many_1").category == nil)
        // From the sender's page there is no mail to go by.
        #expect(try await form(store, from: nil).category == nil)
    }

    @Test func itStartsFromThePersonsRuleForThatSenderWhosePlaceItTakes() async throws {
        let server = SampleServer(SampleData.many(3), bulk: true)
        let store = try await filledStore(server)
        let first = try await form(store)
        (first.category, first.place, first.marksRead) = (.notification, .archive, true)
        #expect(first.replaces(in: store) == nil)
        #expect(await first.save(in: store))

        await store.perform(.categorize(.receipt), on: ["many_2"])
        let second = try await form(store, from: "many_2")
        #expect(second.category == .notification && second.place == .archive && second.marksRead)
        #expect(second.rule == nil && second.replaces(in: store)?.then == [.categorize(.notification), .read, .done])
        // Changing that one takes no other's place.
        let own = try #require(second.replaces(in: store))
        #expect(RuleForm(changing: own).replaces(in: store) == nil)
        // It is for other mail once it is for some of theirs only.
        second.subject = "offer"
        #expect(second.replaces(in: store) == nil)
    }

    // MARK: What it does

    @Test func whatItDoesInOrder() async throws {
        let store = try await filledStore(SampleServer(SampleData.many(1), bulk: true))
        let form = try await form(store)
        (form.category, form.marksRead, form.task, form.place) = (.invoice, true, .always, .toReply)
        #expect(form.then == [.categorize(.invoice), .task(nil), .read, .stack(.replyLater)])
        (form.category, form.task, form.place) = (nil, .never, .pinned)
        #expect(form.then == [.notTask, .read, .stack(.setAside)])
        // Mail that is put away is no task, whatever was chosen before.
        #expect(form.asksTasks)
        form.place = .archive
        #expect(!form.asksTasks && form.then == [.read, .done])
        form.place = .trash
        #expect(!form.asksTasks && form.then == [.read, .trash])
        (form.marksRead, form.place) = (false, .asUsual)
        #expect(form.then == [.notTask])
        form.task = .asUsual
        #expect(form.then.isEmpty && !form.canSave)
    }

    @Test func theSubjectsWordsNarrowIt() async throws {
        let store = try await filledStore(SampleServer(SampleData.many(1), bulk: true))
        let form = try await form(store)
        form.place = .archive
        form.subject = "  Your parcel \n"
        #expect(form.match == RuleMatch(from: Self.bulk.address, subjectContains: "Your parcel"))
        #expect(
            form.sentence
                == "Mail from Bulk Offers (offers@bulk.example) with “Your parcel” in the subject is archived")
        form.subject = " "
        #expect(form.match == Self.from)
    }

    // MARK: Changing one

    @Test func aRuleKeepsItsWordsUntilItIsChanged() async throws {
        let server = SampleServer(bulk: true)
        let store = try await filledStore(server)
        let rule = try rule("rul_1", in: store)
        let form = RuleForm(changing: rule)
        #expect(form.sentence == rule.text && form.then == rule.then && form.match == rule.match && form.canSave)
        #expect(form.category == .receipt && form.place == .archive && form.mailID == nil)
        // Nothing changed is nothing to keep.
        let asked = server.requests.count
        #expect(await form.save(in: store))
        #expect(server.requests.count == asked && store.lastAction == nil)

        form.place = .asUsual
        #expect(form.sentence == "Mail from everyone at paperloop.example is a receipt")
        form.place = .archive
        #expect(form.sentence == rule.text)
        form.place = .trash
        #expect(await form.save(in: store))
        #expect(
            server.bodies("PATCH /v1/rules/rul_1") == [
                json(
                    #"""
                    {"text":"Mail from everyone at paperloop.example is a receipt and moved to Trash",
                     "match":{"domain":"paperloop.example"},
                     "then":[{"kind":"categorize","category":"receipt"},{"kind":"trash"}]}
                    """#)
            ])
        #expect(server.data.rules.count == 4)
    }

    @Test func aRulesOwnMatchStaysWhateverItIs() async throws {
        let store = try await filledStore(SampleServer(bulk: true))
        let rule = try rule("rul_4", in: store)
        let form = RuleForm(changing: rule)
        #expect(form.choices == [RuleMatch(automated: true)] && form.subject == "shipped")
        #expect(form.match == rule.match && form.sentence == rule.text)
        await form.look(in: store)
        #expect(form.choices == [RuleMatch(automated: true)])
        form.place = .archive
        #expect(form.sentence == "Automatic mail with “shipped” in the subject is an update and archived")
    }

    @Test func whatTheFormCannotSayStaysInTheRule() async throws {
        let store = try await filledStore(SampleServer(bulk: true))
        var rule = try rule("rul_1", in: store)
        let task = TaskInput(kind: .todo, action: "Pay Paperloop")
        rule.then = [.allowSender, .task(task), .unknown(kind: "mute", payload: .object(["kind": .string("mute")]))]
        let form = RuleForm(changing: rule)
        #expect(form.task == .always && form.then == rule.then)
        form.category = .invoice
        #expect(
            form.then == [
                .categorize(.invoice), .allowSender,
                .unknown(kind: "mute", payload: .object(["kind": .string("mute")])),
                .task(task),
            ])
        form.category = nil
        #expect(form.then == rule.then)
    }

    @Test func aRuleForAnyMailWithTheseWordsNeedsThem() async throws {
        let server = SampleServer(bulk: true)
        let store = try await filledStore(server)
        var rule = try rule("rul_4", in: store)
        rule.match = RuleMatch(subjectContains: "shipped")
        let form = RuleForm(changing: rule)
        #expect(form.whose == RuleMatch() && form.canSave)
        form.subject = " "
        #expect(!form.canSave && !form.then.isEmpty)
        // Without them it would fit every mail there is, which nobody asks about.
        let asked = server.requests.count
        await form.count(in: store)
        #expect(server.requests.count == asked && form.present == nil)
    }

    @Test func whatARuleDoesIsReadBack() async throws {
        var rule = try rule("rul_1", in: try await filledStore(SampleServer(bulk: true)))
        let places: [(ActionInput, RuleForm.Place)] = [
            (.done, .archive), (.stack(.replyLater), .toReply), (.stack(.setAside), .pinned), (.trash, .trash),
        ]
        for (action, place) in places {
            rule.then = [action]
            let form = RuleForm(changing: rule)
            #expect(form.place == place && form.category == nil && !form.marksRead && form.task == .asUsual)
        }
        rule.then = [.read, .notTask]
        let form = RuleForm(changing: rule)
        #expect(form.place == .asUsual && form.marksRead && form.task == .never)
    }

    @Test func savingASuggestionAcceptsItEvenUnchanged() async throws {
        let server = SampleServer(bulk: true)
        let store = try await filledStore(server)
        let form = RuleForm(changing: try rule("rul_4", in: store))
        #expect(await form.save(in: store))
        #expect(try rule("rul_4", in: store).enabled)
        #expect(server.bodies("PATCH /v1/rules/rul_4").first?["enabled"] == .bool(true))
    }

    // MARK: Who else, and how much mail

    @Test func itOffersTheDomainAndTheMailingList() async throws {
        let server = SampleServer(SampleData.many(3), bulk: true)
        server.state.withLock { state in
            for index in state.data.messages.indices {
                switch state.data.messages[index].threadId {
                case "many_1", "many_2": state.data.messages[index].listId = "offers.bulk.example"
                case "many_3": state.data.messages[index].from.email = "help@bulk.example"
                default: break
                }
            }
        }
        let store = try await filledStore(server)
        let form = try await form(store)
        #expect(form.count(of: Self.from) == nil && form.present == nil)
        await form.look(in: store)
        let list = RuleMatch(listId: "offers.bulk.example")
        #expect(form.choices == [Self.from, Self.atDomain, list])
        #expect(form.choices.map(form.count) == [2, 3, 2])
        #expect(form.present?.newest.map(\.id) == ["many_1", "many_2"])
        form.whose = Self.atDomain
        #expect(form.present?.threads == 3)
        // Looking again, as a sheet shown again does, offers and asks nothing more.
        let asked = server.requests.count
        await form.look(in: store)
        await form.count(in: store)
        #expect(form.choices.count == 3 && server.requests.count == asked)
    }

    /// Mail the person sends to a list is not mail from it.
    @Test func theListOfAMailThePersonWroteIsNotOffered() async throws {
        let server = SampleServer(SampleData.many(1), bulk: true)
        server.state.withLock { state in
            for index in state.data.messages.indices where state.data.messages[index].threadId == "many_1" {
                state.data.messages[index].listId = "offers.bulk.example"
                state.data.messages[index].outgoing = true
            }
        }
        let store = try await filledStore(server)
        let form = try await form(store)
        await form.look(in: store)
        #expect(form.choices.allSatisfy { $0.listId == nil })
    }

    @Test func aDomainAnybodyCanHaveAnAddressAtIsNotOffered() async throws {
        let server = SampleServer(SampleData.many(3), bulk: true)
        server.state.withLock { $0.anyonesDomains = ["bulk.example"] }
        let store = try await filledStore(server)
        let form = try await form(store)
        await form.look(in: store)
        #expect(form.choices == [Self.from] && form.count(of: Self.from) == 3)
    }

    @Test func aRuleForAListOrADomainOffersNothingElse() async throws {
        let store = try await filledStore(SampleServer(bulk: true))
        let mail = try #require(await store.currentThread(id: "thr_4"))
        for id in ["rul_1", "rul_2"] {
            let form = RuleForm(changing: try rule(id, in: store), mail: id == "rul_2" ? mail : nil)
            let choices = form.choices
            await form.look(in: store)
            #expect(form.choices == choices && choices.count == 1 && form.count(of: choices[0]) != nil)
        }
    }

    @Test func theSubjectsWordsAreCountedToo() async throws {
        let server = SampleServer(SampleData.many(12), bulk: true)
        let store = try await filledStore(server)
        let form = try await form(store, from: "many_1")
        form.place = .archive
        await form.look(in: store)
        form.subject = "offer 1"
        #expect(form.count(of: Self.from) == nil && form.present == nil)  // not said yet
        await form.count(in: store)
        #expect(form.count(of: Self.from) == 4 && form.count(of: Self.atDomain) == 4)  // 1, 10, 11 and 12
        // Back to what is known already, without asking.
        let asked = server.asked(Self.matches)
        form.subject = ""
        #expect(form.count(of: Self.from) == 12)
        await form.count(in: store)
        #expect(server.asked(Self.matches) == asked)
        // Only the mail it was opened from is nothing to offer.
        form.subject = "Offer 11"
        await form.count(in: store)
        #expect(form.count(of: Self.from) == 1 && form.present?.threads == 1)
        let own = try await self.form(store, from: "many_11")
        own.subject = "Offer 11"
        await own.count(in: store)
        #expect(own.count(of: Self.from) == 1 && own.present == nil)
        own.subject = "nothing like it"
        await own.count(in: store)
        #expect(own.count(of: Self.from) == 0 && own.present == nil)
    }

    /// The server leaves out mail the person wrote in, such as the conversation a rule is made from.
    @Test func theMailItWasOpenedFromIsCountedEvenThen() async throws {
        let server = SampleServer(SampleData.many(2), bulk: true)
        let store = try await filledStore(server)
        for (mail, count) in [("many_1", 1), (nil, 0)] {
            server.failOnce(Self.matches, with: .raw(#"{"threads":0,"newest":[]}"#))
            let form = try await form(store, from: mail)
            await form.count(in: store)
            #expect(form.count(of: Self.from) == count && form.present == nil)
        }
    }

    @Test func aMatchIsAskedForOnceAtATimeAndAgainAfterAFailure() async throws {
        let server = SampleServer(SampleData.many(2), bulk: true)
        let store = try await filledStore(server)
        let form = try await form(store)
        let gate = server.hold(Self.matches)
        let first = Task { await form.count(in: store) }
        try await waitUntil("the count is asked for") { server.asked(Self.matches) == 1 }
        var isDone = false
        Task {
            await form.count(in: store)
            isDone = true
        }
        try await waitUntil("asking again waits for nothing") { isDone }
        #expect(server.asked(Self.matches) == 1)
        await gate.open()
        await first.value
        #expect(form.count(of: Self.from) == 2)

        server.failOnce(Self.matches, with: .noConnection)
        form.subject = "offer"
        await form.count(in: store)
        #expect(form.count(of: Self.from) == nil && store.problem == nil)
        await form.count(in: store)
        #expect(form.count(of: Self.from) == 2)
    }

    @Test func theSendersNameComesFromTheirMailWhenItIsNotKnown() async throws {
        var data = SampleData.many(2)
        for index in data.threads.indices where data.threads[index].id.hasPrefix("many_") {
            data.threads[index].participants = [Address(name: "Bulk Offers", email: "Offers@Bulk.example")]
        }
        let store = try await filledStore(SampleServer(data, bulk: true))
        let form = RuleForm(for: Self.bulk, name: nil, in: store)
        form.place = .archive
        #expect(form.sentence == "Mail from offers@bulk.example is archived")
        await form.look(in: store)
        #expect(form.name == "Bulk Offers")
        #expect(form.sentence == "Mail from Bulk Offers (offers@bulk.example) is archived")
        // A name that is known stays.
        let known = RuleForm(for: Self.bulk, name: "Offers", in: store)
        await known.look(in: store)
        #expect(known.present?.threads == 2 && known.name == "Offers")
    }

    @Test func anOlderServerIsAskedNothing() async throws {
        let server = SampleServer(SampleData.many(2))
        let store = try await filledStore(server)
        // Nor about the domain, for a rule that names one address.
        var named = try rule("rul_1", in: store)
        named.match = Self.from
        let one = RuleForm(changing: named)
        let form = RuleForm(changing: try rule("rul_1", in: store))
        let asked = server.requests.count
        await one.look(in: store)
        await form.look(in: store)
        await form.count(in: store)
        #expect(server.requests.count == asked && form.present == nil && one.choices == [Self.from])
        form.place = .asUsual
        #expect(await form.save(in: store))
        #expect(try rule("rul_1", in: store).then == [.categorize(.receipt)])
    }

    // MARK: Saving

    @Test func theMailItWasOpenedFromIsSortedAndTheRestWhenAsked() async throws {
        let server = SampleServer(SampleData.many(3), bulk: true)
        let store = try await filledStore(server)
        let form = try await form(store, from: "many_2")
        form.place = .archive
        await form.look(in: store)
        #expect(await form.save(in: store))
        let first = try #require(store.lastAction?.rule)
        #expect(server.bodies("POST /v1/rules/\(first.rule.id)/apply") == [json(#"{"threadIds":["many_2"]}"#)])
        #expect(first.rule.text == "Mail from Bulk Offers (offers@bulk.example) is archived")

        let page = RuleForm(for: Self.bulk, name: "Bulk Offers", in: store)
        page.marksRead = true
        await page.look(in: store)
        page.sortsPresent = true
        #expect(await page.save(in: store))
        let second = try #require(store.lastAction?.rule)
        #expect(server.bodies("POST /v1/rules/\(second.rule.id)/apply") == [json(#"{"all":true}"#)])
        #expect(second.replaced.map(\.id) == [first.rule.id] && second.changed == 3)
    }

    /// Asked for, and then narrowed to words no mail here has.
    @Test func thereIsNothingToSortWhenNoMailFits() async throws {
        let server = SampleServer(SampleData.many(3), bulk: true)
        let store = try await filledStore(server)
        let form = try await form(store, from: nil)
        form.place = .archive
        await form.look(in: store)
        form.sortsPresent = true
        form.subject = "Nothing like it"
        await form.count(in: store)
        #expect(form.count(of: Self.from) == 0 && form.present == nil)
        #expect(await form.save(in: store))
        #expect(!server.requests.contains { $0.url?.path.hasSuffix("/apply") == true })
    }

    /// The app then leaves the mail's page, as after archiving it by hand.
    @Test func archivedOrThrownAwayTheMailItWasOpenedFromIsGone() async throws {
        let store = try await filledStore(SampleServer(SampleData.many(3), bulk: true))
        let form = try await form(store)
        for place in RuleForm.Place.allCases {
            form.place = place
            #expect(form.takesItsMailAway == (place == .archive || place == .trash), "\(place)")
        }
        // Not when the rule asks for words its subject, "Offer 1", lacks.
        form.place = .archive
        form.subject = " offer "
        #expect(form.sortsItsMail && form.takesItsMailAway)
        form.subject = "Invoice"
        #expect(!form.sortsItsMail && !form.takesItsMailAway)
        // Opened from the sender's page, it has no such mail.
        let page = try await self.form(store, from: nil)
        page.place = .archive
        #expect(!page.takesItsMailAway)
    }

    @Test func aRuleThatIsOffSortsNothingHere() async throws {
        let server = SampleServer(SampleData.many(3), bulk: true)
        let store = try await filledStore(server)
        #expect(await store.setRule(try rule("rul_1", in: store), enabled: false) == nil)
        let form = RuleForm(changing: try rule("rul_1", in: store))
        await form.look(in: store)
        #expect(form.count(of: form.whose) == 1 && form.present == nil && !form.sorts)
        // It archives, but not the mail it was opened from.
        let mail = try #require(await store.currentThread(id: "many_1"))
        let fromMail = RuleForm(changing: try rule("rul_1", in: store), mail: mail)
        #expect(fromMail.place == .archive && !fromMail.takesItsMailAway)
        // A suggestion will be on, so it can.
        let suggestion = RuleForm(changing: try rule("rul_4", in: store))
        suggestion.subject = "a"
        await suggestion.look(in: store)
        #expect(suggestion.present?.threads ?? 0 > 0 && suggestion.sorts)
    }

    @Test func unchangedItStillSortsTheMailAlreadyHere() async throws {
        let server = SampleServer(bulk: true)
        let store = try await filledStore(server)
        let form = RuleForm(changing: try rule("rul_1", in: store))
        await form.look(in: store)
        form.sortsPresent = true
        #expect(await form.save(in: store))
        #expect(server.bodies("POST /v1/rules/rul_1/apply") == [json(#"{"all":true}"#)])
    }

    @Test func aRefusalIsSaidInTheFormAndEverythingStays() async throws {
        let server = SampleServer(SampleData.many(3), bulk: true)
        let store = try await filledStore(server)
        let form = try await form(store)
        #expect(await form.save(in: store) == false && form.refusal == nil)  // nothing to keep
        form.place = .archive
        let route = "POST /v1/inboxes/inb_northwind/rules"
        server.failOnce(route, with: .error("invalid", "A subject is one line.", status: 400))
        #expect(await form.save(in: store) == false)
        #expect(form.refusal == "A subject is one line." && !form.isSaving && store.problem == nil)
        #expect(form.place == .archive)

        // Asked again, it is refused no more; pressed twice, it is made once.
        let gate = server.hold(route)
        let save = Task { await form.save(in: store) }
        try await waitUntil("it is being saved") { form.isSaving }
        #expect(form.refusal == nil)
        var again: Bool?
        Task { again = await form.save(in: store) }
        try await waitUntil("a second press waits for nothing") { again != nil }
        #expect(again == false)
        await gate.open()
        #expect(await save.value)
        #expect(server.data.rules.count == 5)
    }

    @Test func removedItIsGoneOrTheFormSaysWhyNot() async throws {
        let server = SampleServer(SampleData.many(3), bulk: true)
        let store = try await filledStore(server)
        func ids() -> [String] { store.lists.rules(inbox: "inb_northwind").map(\.id) }
        let form = RuleForm(changing: try #require(store.lists.rules(inbox: "inb_northwind").first))
        #expect(form.rule?.id == "rul_1" && ids() == ["rul_1", "rul_2"])
        server.failOnce("DELETE /v1/rules/rul_1", with: .error("conflict", "Not now.", status: 409))
        #expect(await form.remove(in: store) == false)
        #expect(form.refusal == "Not now." && ids() == ["rul_1", "rul_2"])
        #expect(await form.remove(in: store))
        #expect(form.refusal == nil && ids() == ["rul_2"])
        // A new one is nothing to remove.
        #expect(try await self.form(store).remove(in: store) == false)
    }
}
