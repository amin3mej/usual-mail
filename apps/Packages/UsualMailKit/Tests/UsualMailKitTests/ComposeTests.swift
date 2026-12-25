import Foundation
import Testing

@testable import UsualMailKit

/// A store on the sample and the stand-in server, loaded, for the composer's tests.
@MainActor
func composingStore(_ server: SampleServer) async throws -> MailStore {
    let store = try await makeStore(server)
    await store.loadFromDisk()
    await store.loadServerInfo()
    return store
}

/// Opens a composer that saves only when asked, so a test says when.
@MainActor
func composer(_ target: ComposeTarget, _ store: MailStore, saveDelay: Duration = .seconds(3600)) async -> ComposeModel {
    let model = ComposeModel(target, store: store)
    model.saveDelay = saveDelay
    await model.open()
    return model
}

extension SampleServer {
    /// The requests about drafts so far, as "POST /v1/drafts".
    var draftRequests: [String] {
        requests.map { "\($0.httpMethod!) \($0.pathAndQuery)" }.filter { $0.contains("/v1/drafts") }
    }
}

/// Writing a mail (`ComposeModel`): who it is from, what is kept and when, and how it closes.
@MainActor
struct ComposeTests {
    let sample = SampleData.bundled
    let kestrel = Address(name: "Kestrel Roasters", email: "accounts@kestrel.example")

    @Test func writingIsOfferedOnceTheInboxesSayHowTheySend() async throws {
        var older = sample
        for index in older.inboxes.indices { older.inboxes[index].sending = nil }
        let store = try await makeStore(SampleServer(older), local: try LocalStore())
        await store.refresh()
        #expect(!store.canWrite)  // a server before 0.4.0
        let new = try await composingStore(SampleServer())
        #expect(new.canWrite && new.maxFilesBytes == 25_000_000)
    }

    @Test func aNewMailFromEveryInboxAsksWhichCompanyWrites() async throws {
        let server = SampleServer()
        let store = try await composingStore(server)
        let model = await composer(.new(), store)
        #expect(model.phase == .writing && model.inbox == nil && model.sender == nil)
        #expect(model.inboxChoices.map(\.id) == ["inb_northwind", "inb_harbor", "inb_personal"])
        let harbor = try #require(store.lists.inbox(id: "inb_harbor"))
        model.choose(harbor, address: harbor.sendAddresses[1])
        #expect(model.sender?.email == "orders@harborpine.example" && model.sender?.name == "Harbor & Pine Orders")
        // Saying who writes is nothing worth keeping yet.
        #expect(await model.save())
        #expect(server.draftRequests.isEmpty && model.saved == .nothing)
        model.add(kestrel, to: .to)
        model.subject = "Beans"
        #expect(await model.save())
        #expect(model.saved == .saved && model.draftId != nil)
        let id = try #require(model.draftId)
        let kept = try #require(server.draft(id))
        #expect(kept.from == "orders@harborpine.example" && kept.to == [kestrel] && kept.subject == "Beans")
        #expect(kept.quote == nil && kept.threadId == nil)
    }

    @Test func aNewMailFromOneInboxNeedsNoChoice() async throws {
        let model = await composer(.new(inboxId: "inb_personal"), try await composingStore(SampleServer()))
        #expect(model.inbox?.id == "inb_personal" && model.sender?.email == "me@home.example")
        // It may still be written from another.
        #expect(model.mayChooseSender)
    }

    @Test func aNewMailMovesToAnotherInboxWithItsDraft() async throws {
        let server = SampleServer()
        let store = try await composingStore(server)
        let model = await composer(.new(inboxId: "inb_northwind"), store)
        model.body = "Hello"
        await model.save()
        let id = try #require(model.draftId)
        model.choose(try #require(store.lists.inbox(id: "inb_harbor")))
        await model.save()
        #expect(model.draftId == id && server.draft(id)?.inboxId == "inb_harbor")
        #expect(server.draft(id)?.from == "founder@harborpine.example")
    }

    @Test func aReplyIsFromTheAddressTheMailCameToAndCantBeMoved() async throws {
        let server = SampleServer()
        let store = try await composingStore(server)
        let model = await composer(.reply(threadId: "thr_7"), store)
        #expect(model.kind == .reply && model.original?.id == "msg_7b" && model.quote)
        #expect(model.conversation?.messages.map(\.id) == ["msg_7a", "msg_7b"])
        #expect(model.sender?.email == "founder@harborpine.example" && !model.mayChooseSender)
        #expect(model.to.map(\.email) == ["lotte@brandtphoto.example"])
        model.choose(try #require(store.lists.inbox(id: "inb_personal")))
        #expect(model.inbox?.id == "inb_harbor")
        model.body = "Thank you!"
        await model.save()
        let sent = try #require(server.requests.last?.jsonBody)
        #expect(sent["threadId"] == "thr_7" && sent["inReplyToMessageId"] == "msg_7b" && sent["quote"] == true)
    }

    @Test func aMomentAfterAChangeItSavesItself() async throws {
        let server = SampleServer()
        let store = try await composingStore(server)
        let model = await composer(.reply(threadId: "thr_7"), store, saveDelay: .milliseconds(20))
        model.body = "Th"
        model.body = "Thank you"
        try await waitUntil("it saved") { model.saved == .saved }
        #expect(server.draftRequests == ["POST /v1/drafts"])  // once for both
        #expect(store.lists.drafts.first?.body == "Thank you")
        #expect(store.openThread == nil)
    }

    @Test func aFailedSaveSaysWhyAndTheNextOneCatchesUp() async throws {
        let server = SampleServer()
        let model = await composer(.reply(threadId: "thr_7"), try await composingStore(server))
        server.failOnce("POST /v1/drafts", with: .error("internal", "The server had a problem", status: 500))
        model.body = "Thank you"
        #expect(await !model.save())
        #expect(model.saved == .failed("The server had a problem") && model.draftId == nil)
        #expect(await model.save())
        #expect(model.saved == .saved && model.draftId != nil)
    }

    /// Pressing Send or closing the window while it saves itself. Many wait here, so that some hear of the save's end
    /// before the call that began it does: one of those once asked for good whether it was over, and the app hung.
    @Test func callsDuringASaveWaitForItAndTheAppGoesOn() async throws {
        let stuck = DispatchWorkItem { fatalError("A save never let go of the main actor") }
        DispatchQueue.global().asyncAfter(deadline: .now() + 300, execute: stuck)
        defer { stuck.cancel() }
        let server = SampleServer()
        let store = try await composingStore(server)
        let model = await composer(.new(inboxId: "inb_harbor"), store)
        let gate = server.hold("POST /v1/drafts")
        model.body = "Hello"
        let first = Task { await model.save() }
        try await waitUntil("the first save asked the server") { model.saved == .saving }
        let others = (0..<20).map { _ in Task { await model.save() } }
        let closing = Task { await model.close() }
        for _ in 0..<50 { await Task.yield() }
        #expect(server.answers("POST /v1/drafts") == 0 && model.phase == .writing)
        await gate.open()
        #expect(await first.value)
        for other in others { #expect(await other.value) }
        #expect(await closing.value && model.phase == .finished)
        #expect(server.draftRequests == ["POST /v1/drafts"], "nothing was left for the others to save")
    }

    @Test func closingKeepsWhatIsWrittenAndNothingElse() async throws {
        let server = SampleServer()
        let store = try await composingStore(server)
        // Nothing written: nothing kept.
        let untouched = await composer(.reply(threadId: "thr_7"), store)
        #expect(await untouched.close())
        #expect(untouched.phase == .finished && server.draftRequests.isEmpty)
        // Words are kept, also ones typed since the last save.
        let written = await composer(.reply(threadId: "thr_7"), store)
        written.body = "Thank you"
        await written.save()
        written.body = "Thank you!"
        #expect(await written.close())
        let id = try #require(written.draftId)
        #expect(server.draft(id)?.body == "Thank you!")
        // Emptied again: its draft goes too.
        let emptied = await composer(.new(inboxId: "inb_harbor"), store)
        emptied.subject = "Beans"
        await emptied.save()
        let second = try #require(emptied.draftId)
        emptied.subject = ""
        #expect(await emptied.close())
        await emptied.clearing?.value
        #expect(server.draft(second) == nil && !store.lists.drafts.contains { $0.id == second })
        // An address typed and not yet taken is kept.
        let typing = await composer(.new(inboxId: "inb_harbor"), store)
        typing.typed[.to] = "accounts@kestrel.example"
        #expect(await typing.close())
        let third = try #require(typing.draftId)
        #expect(server.draft(third)?.to.map(\.email) == ["accounts@kestrel.example"])
    }

    @Test func whatCantBeSavedStaysOpen() async throws {
        let server = SampleServer()
        let model = await composer(.reply(threadId: "thr_7"), try await composingStore(server))
        model.body = "Thank you"
        server.failOnce("POST /v1/drafts", with: .error("internal", "The server had a problem", status: 500))
        #expect(await !model.close())
        #expect(model.phase == .writing && model.saved == .failed("The server had a problem"))
        model.leaveUnsaved()
        #expect(model.phase == .finished)
    }

    @Test func theirOwnUnfinishedReplyGoesOn() async throws {
        let server = SampleServer()
        let store = try await composingStore(server)
        let first = await composer(.reply(threadId: "thr_7"), store)
        first.body = "Thank you"
        await first.close()
        let again = await composer(.reply(threadId: "thr_7"), store)
        #expect(again.draftId == first.draftId && again.body == "Thank you" && again.saved == .saved)
        await again.close()
        #expect(server.data.drafts.filter { $0.threadId == "thr_7" && $0.state == .draft }.count == 1)
        // The agent's draft in this conversation is its own; the person starts afresh.
        let fresh = await composer(.reply(threadId: "thr_1"), store)
        #expect(fresh.draftId == nil && fresh.body.isEmpty)
    }

    @Test func anAgentsDraftOpensToGoOnWith() async throws {
        let server = SampleServer()
        let store = try await composingStore(server)
        let draft = sample.drafts[0]
        let model = await composer(store.composeTarget(for: draft), store)
        #expect(model.kind == .reply && model.body == draft.body && model.original?.id == "msg_1b")
        #expect(model.conversation?.thread.id == "thr_1")
        #expect(model.sender?.email == "hello@northwind.example" && !model.quote)  // as the draft says
        #expect(await model.close())
        #expect(server.draftRequests.isEmpty)  // looked at, not changed
        model.body = "ignored"
    }

    @Test func aDraftOpenInAComposerOpensThatOne() async throws {
        let store = try await composingStore(SampleServer())
        let target = ComposeTarget.reply(threadId: "thr_7")
        let model = await composer(target, store)
        model.body = "Thank you"
        await model.save()
        let draft = try #require(store.lists.drafts.first { $0.id == model.draftId })
        #expect(store.composeTarget(for: draft) == target)
        await model.close()
        #expect(store.composeTarget(for: draft) == .draft(draft.id))
    }

    @Test func aDraftDeletedElsewhereIsKeptAsANewOne() async throws {
        let server = SampleServer()
        let model = await composer(.reply(threadId: "thr_7"), try await composingStore(server))
        model.body = "Thank you"
        await model.save()
        let first = try #require(model.draftId)
        server.state.withLock { $0.data.drafts.removeAll { $0.id == first } }
        model.body = "Thank you!"
        #expect(await model.save())
        let second = try #require(model.draftId)
        #expect(second != first && server.draft(second)?.body == "Thank you!")
        #expect(model.note == ComposeModel.parted(.deleted, withoutFiles: false))
    }

    @Test func whatIsntThereSaysSo() async throws {
        let store = try await composingStore(SampleServer())
        #expect(await composer(.draft("drf_9"), store).phase == .gone(ComposeModel.draftGone))
        #expect(await composer(.draft("drf_2"), store).phase == .gone(ComposeModel.alreadySent))
        #expect(await composer(.reply(threadId: "thr_none"), store).phase == .gone(ComposeModel.mailGone))
    }

    @Test func throwingItAwayDeletesItsDraft() async throws {
        let server = SampleServer()
        let store = try await composingStore(server)
        let model = await composer(.draft("drf_4"), store)
        #expect(model.failure == "The mail server refused orders@kestrel.example: no such mailbox here")
        #expect(await model.discard())
        #expect(model.phase == .finished && server.draft("drf_4") == nil)
        #expect(!store.lists.drafts.contains { $0.id == "drf_4" })
    }

    @Test func quittingSavesEveryOpenMail() async throws {
        let server = SampleServer()
        let store = try await composingStore(server)
        let one = await composer(.reply(threadId: "thr_7"), store)
        let two = await composer(.new(inboxId: "inb_harbor"), store)
        #expect(store.unsavedMail == nil)
        one.body = "Thank you"
        two.subject = "Beans"
        #expect(store.unsavedMail == .words)
        #expect(await store.saveOpenMail())
        #expect(store.unsavedMail == nil && server.data.drafts.count == sample.drafts.count + 2)
    }

    @Test func theSampleKeepsAndSendsNothing() async throws {
        let store = try await MailStore.sample()
        await store.loadFromDisk()
        #expect(store.canWrite)
        let model = await composer(.reply(threadId: "thr_7"), store)
        model.body = "Thank you"
        #expect(await model.save())
        #expect(model.saved == .nothing && model.draftId == nil)
        #expect(await !model.send())
        #expect(model.phase == .writing && model.problem == Onboarding.Sample.noSending)
        #expect(await model.close())
        #expect(store.problem == nil)
    }
}

/// Whom a mail goes to: typed, pasted and suggested.
@MainActor
struct ComposePeopleTests {
    @Test func whatIsTypedBecomesPeople() async throws {
        let model = await composer(.new(inboxId: "inb_harbor"), try await composingStore(SampleServer()))
        model.typed[.to] = "Dana Whitfield <dana@lumen.example>, marek"
        #expect(!model.takeTyped(in: .to))
        #expect(model.to == [Address(name: "Dana Whitfield", email: "dana@lumen.example")])
        #expect(model.typed[.to] == "marek")  // not an address, so it stays to be finished
        #expect(await !model.send())
        #expect(model.problem == "“marek” isn't an email address.")
        model.typed[.to] = "marek@northwind.example"
        #expect(model.takeTyped(in: .to) && model.typed[.to] == nil && model.to.count == 2)
        // Once is enough.
        model.typed[.to] = "Dana@lumen.example"
        model.takeTyped(in: .to)
        #expect(model.to.count == 2)
        model.remove(model.to[0], from: .to)
        #expect(model.to.map(\.email) == ["marek@northwind.example"])
    }

    /// "Boss" may answer from anywhere: whoever the answered mail names nowhere but as where answers go is shown with
    /// their address, and so is a name that reads like another one.
    @Test func whereAnswersGoIsShownWhenTheMailDidntComeFromThere() async throws {
        let server = SampleServer()
        let elsewhere = Address(name: "Dana Whitfield", email: "dana@elsewhere.example")
        server.state.withLock { state in
            let index = state.data.messages.firstIndex { $0.id == "msg_1b" }!
            state.data.messages[index].replyTo = [elsewhere]
        }
        let store = try await composingStore(server)
        await store.open(threadID: "thr_1", markingRead: false)
        let model = await composer(.reply(threadId: "thr_1"), store)
        #expect(model.to == [elsewhere] && model.showsAddress(of: elsewhere))
        let original = try #require(model.original)
        #expect(!model.showsAddress(of: original.from))
        #expect(!model.showsAddress(of: Address(name: "Ines Carvalho", email: "ines@lumen.example")))
        // Asked for at the address it came from, it says nothing new.
        var usual = original
        usual.replyTo = [Address(name: "Dana", email: original.from.email.uppercased())]
        model.original = usual
        #expect(!model.showsAddress(of: usual.replyTo![0]))
        // A name that is another address, in any mail.
        let fresh = await composer(.new(inboxId: "inb_harbor"), store)
        #expect(fresh.showsAddress(of: Address(name: "boss@northwind.example", email: "x@elsewhere.example")))
        #expect(!fresh.showsAddress(of: Address(name: "Jan@Firma.example", email: "jan@firma.example")))
    }

    @Test func peopleAreSuggestedFromTheServer() async throws {
        let server = SampleServer()
        let dana = Person(email: "dana@lumen.example", name: "Dana Whitfield", lastAt: SampleData.bundled.now)
        let dan = Person(email: "dan@kestrel.example", lastAt: SampleData.bundled.now)
        server.state.withLock { $0.people = [dana, dan] }
        let model = await composer(.new(inboxId: "inb_harbor"), try await composingStore(server))
        model.suggest(for: "d")
        model.suggest(for: "dan")
        try await waitUntil("they came") { !model.suggestions.isEmpty }
        #expect(model.suggestions == [dana, dan])
        #expect(
            server.requests.filter { $0.url?.path == "/v1/people" }.map(\.pathAndQuery) == [
                "/v1/people?q=dan&inboxId=inb_harbor"
            ])
        model.add(dana.address, to: .to)
        #expect(model.suggestions.isEmpty)
        model.suggest(for: "dan")
        try await waitUntil("they came again") { !model.suggestions.isEmpty }
        #expect(model.suggestions == [dan])  // not one who is on it already
    }

    /// Until the server answers, nobody is offered whom the letters typed since rule out.
    @Test func thoseFoundBeforeStayOnlyWhileTheyFit() async throws {
        let server = SampleServer()
        let now = SampleData.bundled.now
        let anna = Person(email: "a.boss@bigclient.example", name: "Anna Boss", lastAt: now)
        let annika = Person(email: "annika@home.example", name: "Annika Berg", lastAt: now)
        server.state.withLock { $0.people = [anna, annika] }
        let model = await composer(.new(inboxId: "inb_harbor"), try await composingStore(server))
        model.suggest(for: "ann")
        try await waitUntil("they came") { model.suggestions == [anna, annika] }
        let gate = server.hold("GET /v1/people")
        model.suggest(for: "anni")
        #expect(model.suggestions == [annika])
        model.suggest(for: "annika@home.example")
        #expect(model.suggestions == [annika])
        model.suggest(for: "annika@home.example.")
        #expect(model.suggestions.isEmpty)
        await gate.open()
    }

    @Test func aPersonBeginsWithEachWordTyped() {
        let person = Person(email: "jose.alvarez@quay.example", name: "José Álvarez-Ruiz", lastAt: .now)
        for typed in [
            "j", "JOSE", "alv", "ruiz", "álv jo", "alvarez-r", "quay", "jose.alvarez@q", "Jose.Alvarez@quay.example",
        ] {
            #expect(person.begins(with: typed), "\(typed)")
        }
        for typed in ["ose", "jose b", "jose@q", "alvarez@quay.example", "@quay", "-", ""] {
            #expect(!person.begins(with: typed), "\(typed)")
        }
    }

    @Test func anAddressBegunSuggestsOnlyThoseThatBeginSo() async throws {
        let server = SampleServer()
        let now = SampleData.bundled.now
        let boss = Person(email: "anna.boss@quay.example", name: "Anna Boss", lastAt: now)
        let anna = Person(email: "anna@quay.example", lastAt: now)
        server.state.withLock { $0.people = [boss, anna] }
        let model = await composer(.new(inboxId: "inb_harbor"), try await composingStore(server))
        model.suggest(for: "anna")
        try await waitUntil("both came") { model.suggestions == [boss, anna] }
        model.suggest(for: "anna@q")
        #expect(model.suggestions == [anna])
        try await waitUntil("the server was asked") { server.requests.count { $0.url?.path == "/v1/people" } == 2 }
        try await Task.sleep(for: .milliseconds(50))
        #expect(model.suggestions == [anna])
    }

    @Test func withoutTheServerTheyComeFromTheMailHere() throws {
        let sample = SampleData.bundled
        let own: Set<String> = ["hello@northwind.example", "founder@harborpine.example"]
        let found = MailStore.people(matching: "whit", in: sample.threads, own: own)
        #expect(found.map(\.email) == ["dana@lumen.example"])  // by the start of any word of the name
        let hello = MailStore.people(matching: "HELLO@", in: sample.threads, own: own)
        #expect(!hello.contains { $0.email == "hello@northwind.example" })  // never the inboxes themselves
        // Not someone still in Screening.
        let screened = try #require(sample.threads.first(where: \.screened)?.participants.first)
        #expect(
            !MailStore.people(matching: screened.email, in: sample.threads, own: own).contains {
                $0.email == screened.email
            })
    }
}
