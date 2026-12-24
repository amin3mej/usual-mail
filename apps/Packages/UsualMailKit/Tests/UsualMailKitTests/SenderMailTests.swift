import Foundation
import Testing

@testable import UsualMailKit

/// A sender's mail as a whole, as core has it (docs/contract-senders.md).
struct SenderMailModelTests {
    @Test func theSenderDecodesAsCoreHasIt() throws {
        let mail = try MailJSON.decoder().decode(
            SenderMail.self,
            from: Data(
                #"""
                {"inboxId":"inb_1","address":"news@shop.example","name":"Shop","standing":"let_in","threads":214,"open":12,
                 "unread":3,"messages":230,"firstAt":"2026-01-04T08:00:00Z","lastAt":"2026-11-16T08:00:00Z"}
                """#.utf8))
        #expect(mail.key == SenderKey(inboxId: "inb_1", address: "news@shop.example"))
        #expect(mail.name == "Shop" && mail.standing == .letIn && mail.avatar == nil && mail.unsubscribe == nil)
        #expect(mail.threads == 214 && mail.open == 12 && mail.unread == 3 && mail.messages == 230)
        #expect(mail.firstAt == time("2026-01-04T08:00:00Z") && mail.lastAt == time("2026-11-16T08:00:00Z"))

        // Somebody the inbox never heard from, and a standing this app doesn't know yet.
        let nobody = try MailJSON.decoder().decode(
            SenderMail.self,
            from: Data(
                #"""
                {"inboxId":"inb_1","address":"a@b.example","standing":"muted","threads":0,"open":0,"unread":0,"messages":0,
                 "firstAt":null,"lastAt":null}
                """#.utf8))
        #expect(nobody.standing == .unknown("muted") && nobody.firstAt == nil && nobody.name == nil)
        #expect(SenderStanding(rawValue: "blocked") == .blocked && SenderStanding(rawValue: "new") == .new)
    }

    @Test func aRecordSaysWhatItBelongsTo() throws {
        let record = #"""
            {"id":"act_1","threadId":"thr_1","inboxId":"inb_1","action":{"kind":"done"},
             "actor":{"kind":"person","deviceId":"dev_1"},"state":"applied","at":"2026-11-16T09:30:00Z","undoable":true,
             "version":1,"silent":false%}
            """#
        func decoded(_ more: String) throws -> ActionRecord {
            let text = record.replacingOccurrences(of: "%", with: more)
            return try MailJSON.decoder().decode(ActionRecord.self, from: Data(text.utf8))
        }
        #expect(try decoded(#","batch":"bat_7""#).batch == "bat_7")
        #expect(try decoded("").batch == nil)
        #expect(try encodedJSON(decoded(""))["batch"] == nil)
    }

    @Test func theRoutesAsCoreNamesThem() async throws {
        let shop = SenderKey(inboxId: "inb_1", address: "News@Shop.example")
        let answer = SenderMail(inboxId: "inb_1", address: shop.address, standing: .letIn)
        let transport = StubTransport { request in
            switch request.url?.path {
            case "/v1/senders/mail": .json(answer)
            case "/v1/senders/threads": .json(Page<MailThread>(items: [], nextCursor: "next"))
            case "/v1/senders/actions": .json(SenderActResult(batch: "bat_1", changed: 3, sender: answer))
            case "/v1/actions/undo": .raw(#"{"undone":2,"left":["thr_1"]}"#)
            default: .json(ActResult(records: []))
            }
        }
        let client = APIClient(server: testServer, token: "tok_1", transport: transport)
        func sent() throws -> (URLRequest, String) {
            let request = try #require(transport.lastRequest)
            return (request, "\(request.httpMethod ?? "") \(request.pathAndQuery)")
        }

        #expect(try await client.senderMail(shop) == answer)
        #expect(try sent().1 == "GET /v1/senders/mail?inboxId=inb_1&address=news%40shop.example")
        #expect(try await client.senderThreads(shop, cursor: "here", limit: 50).nextCursor == "next")
        let threads = try sent().1
        #expect(threads.hasPrefix("GET /v1/senders/threads?inboxId=inb_1&address=news%40shop.example&"))
        #expect(threads.contains("cursor=here") && threads.contains("limit=50"))

        // Thousands of mails take the server a while: longer than any other request may.
        for (action, word) in [(SenderAction.done, "done"), (.read, "read"), (.trash, "trash")] {
            #expect(try await client.act(action, onAllFrom: shop).changed == 3)
            let (request, line) = try sent()
            #expect(line == "POST /v1/senders/actions" && request.timeoutInterval == 600)
            #expect(
                request.jsonBody
                    == json(#"{"inboxId":"inb_1","address":"news@shop.example","action":{"kind":"\#(word)"}}"#))
        }
        #expect(try await client.undo(batch: "bat_1") == UndoBatchResult(undone: 2, left: ["thr_1"]))
        let (undo, line) = try sent()
        #expect(line == "POST /v1/actions/undo" && undo.jsonBody == json(#"{"batch":"bat_1"}"#))
        #expect(undo.timeoutInterval == 600)

        _ = try await client.blockSender(shop)
        #expect(try sent().1 == "POST /v1/senders/block")
        #expect(try sent().0.jsonBody == json(#"{"inboxId":"inb_1","address":"news@shop.example"}"#))
    }

    @Test func anActionIsForTheMailItWouldChange() {
        let at = time("2026-11-16T09:30:00Z")
        let open = MailThread(id: "a", inboxId: "i", subject: "", lastMessageAt: at, unread: true)
        var done = open
        done.done = true
        done.unread = false
        var trashed = open
        trashed.trashed = true
        #expect(SenderAction.done.changes(open) && !SenderAction.done.changes(done))
        #expect(SenderAction.read.changes(open) && !SenderAction.read.changes(done))
        #expect(SenderAction.trash.changes(done) && !SenderAction.trash.changes(trashed))
        #expect(SenderAction.allCases.map(\.action) == [.done, .read, .trash])
    }
}

/// One action on all of a sender's mail, and deciding about them by address, in the store.
@MainActor
struct WholeSenderTests {
    private static let act = "POST /v1/senders/actions"
    private let bulk = SampleData.bulkSender

    @Test func oneRequestDoesAllOfItAndShowsAtOnce() async throws {
        let server = SampleServer(.many(600), bulk: true)
        let store = try await filledStore(server)
        #expect(store.hasSenderMail)
        let mail = server.senderMail(bulk)
        let gate = server.hold(Self.act)
        let archiving = Task { await store.act(.done, onAllFrom: mail) }
        try await waitUntil("they are gone from Reads") { store.offers.isEmpty }
        await gate.open()
        #expect(await archiving.value)
        #expect(server.asked(Self.act) == 1 && server.asked("POST /v1/actions") == 0)

        let recent = try #require(store.lastAction)
        #expect(recent.action == .done && recent.count == 600 && recent.sender?.name == "Bulk Offers")
        #expect(recent.sender?.key == bulk && recent.records.isEmpty)
        // What it did comes as events, which change nothing that shows.
        let batch = try #require(recent.sender?.batch)
        let lists = store.lists
        await store.receive(server.events(of: batch))
        #expect(store.offers.isEmpty && store.lists.home == lists.home)
        #expect(try await store.local.thread(id: "many_600") == server.thread("many_600"))
    }

    @Test func itIsOneStepOfUndo() async throws {
        let server = SampleServer(.many(600), bulk: true)
        let store = try await filledStore(server)
        await store.act(.trash, onAllFrom: server.senderMail(bulk))
        let batch = try #require(store.lastAction?.sender?.batch)
        await store.receive(server.events(of: batch))
        #expect(store.offers.isEmpty)
        server.state.withLock { $0.changedSince = ["many_7"] }
        let gate = server.hold("POST /v1/actions/undo")
        let undoing = Task { await store.undoNewest() }
        try await waitUntil("they are back at once") { store.offers.count == 600 }
        await gate.open()
        #expect(await undoing.value == .action)
        #expect(server.bodies("POST /v1/actions/undo") == [json(#"{"batch":"\#(batch)"}"#)])
        let step = try #require(store.undoneStep)
        #expect(step.outcome == .undone && step.count == 599 && step.left == 1 && step.sender == "Bulk Offers")
        #expect(store.offers.count == 599 && !store.offers.contains("many_7"))
        await store.receive(server.events(of: batch))
        #expect(store.offers.count == 599)
        #expect(await store.undoNewest() == .nothing)
    }

    @Test func undoingCountsWhatTheServerPutBack() async throws {
        var data = SampleData.many(10)
        for index in data.threads.indices {
            // Six this device has never seen: they were archived long ago.
            guard let number = Int(data.threads[index].id.trimmingPrefix("many_")), number > 4 else { continue }
            data.threads[index].done = true
        }
        let server = SampleServer(data, bulk: true)
        let store = try await filledStore(server)
        await store.act(.trash, onAllFrom: server.senderMail(bulk))
        #expect(store.lastAction?.count == 10)
        #expect(await store.undoNewest() == .action)
        #expect(store.undoneStep?.count == 10 && store.undoneStep?.threadIDs.count == 4)

        // All of it changed since: none of it goes back.
        await store.act(.trash, onAllFrom: server.senderMail(bulk))
        server.state.withLock { $0.changedSince = Set(SampleData.manyIDs(1...10)) }
        #expect(await store.undoNewest() == .action)
        let step = try #require(store.undoneStep)
        #expect(step.outcome == .tooLate && step.count == 10 && step.left == 0 && step.sender == "Bulk Offers")
        #expect(Set(step.threadIDs) == Set(SampleData.manyIDs(1...4)) && store.offers.isEmpty)
    }

    @Test func anUndoThatFailsCanBeTriedAgain() async throws {
        let server = SampleServer(.many(20), bulk: true)
        let store = try await filledStore(server)
        await store.act(.done, onAllFrom: server.senderMail(bulk))
        server.failOnce("POST /v1/actions/undo", with: .noConnection)
        await store.undoLastAction()
        #expect(store.undoneStep?.outcome == .failed && store.undoneStep?.count == 20)
        #expect(store.undoneStep?.sender == "Bulk Offers" && store.offers.isEmpty)
        #expect(await store.undoNewest() == .action)
        #expect(store.offers.count == 20)
        // One already taken back elsewhere is passed over quietly.
        await store.perform(.done, on: ["thr_1"])
        await store.act(.done, onAllFrom: server.senderMail(bulk))
        let batch = try #require(store.lastAction?.sender?.batch)
        _ = try await server.client().undo(batch: batch)
        #expect(await store.undoNewest() == .action)
        #expect(store.undoneStep?.threadIDs == ["thr_1"])
    }

    @Test func onesItWouldNotChangeAreLeftAlone() async throws {
        var data = SampleData.many(5)
        let first = data.threads.firstIndex { $0.id == "many_1" }!
        data.threads[first].unread = false
        let server = SampleServer(data, bulk: true)
        let store = try await filledStore(server)
        await store.act(.read, onAllFrom: server.senderMail(bulk))
        #expect(store.lastAction?.count == 4 && store.lastAction?.action == .read)
        #expect(store.ownActions.last?.before.count == 4)
        // Nothing left to change is nothing to undo.
        await store.act(.read, onAllFrom: server.senderMail(bulk))
        #expect(store.lastAction == nil && store.ownActions.count == 1 && store.refusedAsk == nil)
    }

    @Test func aRefusalPutsThemBackAndSaysWhose() async throws {
        let server = SampleServer(.many(20), bulk: true)
        let store = try await filledStore(server)
        server.failOnce(Self.act, with: .noConnection)
        #expect(await store.act(.trash, onAllFrom: server.senderMail(bulk)) == false)
        #expect(store.offers.count == 20 && store.lastAction == nil)
        let refused = try #require(store.refusedAsk)
        #expect(refused.sender == "Bulk Offers" && refused.count == 20 && refused.reason == .offline)
        #expect(refused.action == .trash)
    }

    @Test func aServerBeforeThemHasNoPages() async throws {
        let store = try await filledStore(SampleServer())
        #expect(store.serverInfo != nil && !store.hasSenderMail)
        let sample = try await MailStore.sample()
        #expect(sample.hasSenderMail)
    }

    @Test func blockingThemArchivesWhatIsThereAndCanBeUndone() async throws {
        let server = SampleServer(.many(3), bulk: true)
        let store = try await filledStore(server)
        let gate = server.hold("POST /v1/senders/block")
        let blocking = Task { await store.decide(.blockSender, about: server.senderMail(bulk)) }
        try await waitUntil("their mail is gone from Reads") { store.offers.isEmpty }
        await gate.open()
        #expect(await blocking.value)
        #expect(server.senderMail(bulk).standing == .blocked)
        let recent = try #require(store.lastAction)
        #expect(recent.action == .blockSender && recent.records.map(\.threadId) == ["many_1"])
        #expect(recent.words == nil)
        await store.undoLastAction()
        #expect(store.offers.contains("many_1"))
        #expect(server.requests.last?.pathAndQuery == "/v1/actions/\(recent.records[0].id)/undo")
    }

    @Test func withNoneOfTheirMailLeftTheyAreBlockedAllTheSame() async throws {
        let server = SampleServer(.many(3), bulk: true)
        let store = try await filledStore(server)
        await store.act(.trash, onAllFrom: server.senderMail(bulk))
        #expect(await store.decide(.blockSender, about: server.senderMail(bulk)))
        #expect(server.senderMail(bulk).standing == .blocked)
        // Nothing to record it on, so nothing to undo: letting them in again is the way back.
        #expect(store.lastAction == nil && store.refusedAsk == nil)
        #expect(await store.decide(.allowSender, about: server.senderMail(bulk)))
        #expect(server.senderMail(bulk).standing == .letIn)
    }

    @Test func lettingInABlockedSenderIsUnblocking() async throws {
        let server = SampleServer(.many(3), bulk: true)
        let store = try await filledStore(server)
        await store.decide(.blockSender, about: server.senderMail(bulk))
        await store.decide(.allowSender, about: server.senderMail(bulk))
        #expect(store.lastAction?.words == "Unblocked." && store.lastAction?.action == .allowSender)
        // Somebody new is let in, in the action's own words.
        let tomas = SenderKey(inboxId: "inb_northwind", address: "tomas@brightfield.example")
        #expect(server.senderMail(tomas).standing == .new)
        await store.decide(.allowSender, about: server.senderMail(tomas))
        #expect(store.lastAction?.words == nil && store.lists.screening.isEmpty)
    }

    @Test func aRefusedDecisionPutsTheirMailBack() async throws {
        let server = SampleServer(.many(3), bulk: true)
        let store = try await filledStore(server)
        server.failOnce("POST /v1/senders/block", with: .noConnection)
        #expect(await store.decide(.blockSender, about: server.senderMail(bulk)) == false)
        #expect(store.offers.count == 3 && store.lastAction == nil)
        #expect(store.refusedAsk?.action == .blockSender && store.refusedAsk?.sender == "Bulk Offers")
    }
}
