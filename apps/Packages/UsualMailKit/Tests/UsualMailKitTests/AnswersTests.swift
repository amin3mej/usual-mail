import Foundation
import GRDB
import Testing

@testable import UsualMailKit

/// Answers owed in the Kit (docs/contract-answers.md; the owner's order of 2026-12-23): who owes one as the server sends
/// it, the counts and the server's word for it, "No reply needed" as shown before the server answers and as undo puts it
/// back, both lists from the copy, and a refresh that learns which done threads were answered meanwhile.
@MainActor
struct AnswersTests {
    private let now = SampleData.bundled.now

    private func thread(_ json: String) throws -> MailThread {
        try MailJSON.decoder().decode(MailThread.self, from: Data(json.utf8))
    }

    private let base =
        #""id":"thr_1","inboxId":"inb_1","subject":"s","snippet":"","participants":[],"lastMessageAt":"2026-11-12T08:52:00Z","messageCount":1,"unread":true,"hasAttachments":false,"category":"conversation","categorizedBy":null,"screened":false,"done":false,"stack":null,"comeBackAt":null,"trashed":false,"version":3"#

    @Test func whoOwesAnAnswerDecodesAsTheServerSendsIt() throws {
        #expect(try thread("{\(base),\"answerOwedBy\":\"you\"}").answerOwedBy == .you)
        #expect(try thread("{\(base),\"answerOwedBy\":\"them\"}").answerOwedBy == .them)
        // None yet, or an older server.
        #expect(try thread("{\(base)}").answerOwedBy == nil)
        // A side a newer server sends is kept, and is on neither list.
        let newer = try thread("{\(base),\"answerOwedBy\":\"both\"}")
        #expect(newer.answerOwedBy == .unknown("both") && newer.answerOwedBy?.listName == nil)

        let again = try MailJSON.decoder().decode(MailThread.self, from: try MailJSON.encoder().encode(newer))
        #expect(again == newer)
        let none = String(decoding: try MailJSON.encoder().encode(try thread("{\(base)}")), as: UTF8.self)
        #expect(!none.contains("answerOwedBy"))
        // The names core gives the lists.
        #expect(AnswerOwedBy.known.map(\.listName) == ["You owe a reply", "They owe you a reply"])
    }

    @Test func theCountsAndTheServerSayWhetherThereAreAnswers() throws {
        func counts(_ more: String) throws -> ThreadCounts {
            try MailJSON.decoder().decode(
                ThreadCounts.self,
                from: Data(
                    "{\"home\":1,\"unread\":0,\"categories\":{},\"stacks\":{},\"waiting\":0,\"screened\":0\(more)}".utf8
                ))
        }
        let both = try counts(#","answers":{"you":4,"them":3}"#)
        #expect(both.count(owedBy: .you) == 4 && both.count(owedBy: .them) == 3)
        let older = try counts("")
        #expect(older.answers == nil && older.count(owedBy: .you) == 0)
        // An inbox gone takes its own away.
        let less = both.subtracting(ThreadCounts(answers: [.you: 1, .them: 3]))
        #expect(less.answers == [.you: 3, .them: 0])
        #expect(both.subtracting(ThreadCounts()).answers == both.answers)
        #expect(older.subtracting(less).answers == nil)

        // Core's sample: one the reader owes, two the others owe.
        let sample = SampleData.bundled.counts
        #expect(sample.all.answers == [.you: 1, .them: 2])
        let byInbox = Dictionary(uniqueKeysWithValues: sample.inboxes.map { ($0.inboxId, $0.counts.answers) })
        #expect(
            byInbox == [
                "inb_northwind": [.you: 1, .them: 1], "inb_harbor": [.you: 0, .them: 1],
                "inb_personal": [.you: 0, .them: 0],
            ])

        func info(_ more: String) throws -> ServerInfo {
            try MailJSON.decoder().decode(
                ServerInfo.self,
                from: Data("{\"name\":\"usual-mail\",\"version\":\"0.4.0\",\"apiVersion\":1\(more)}".utf8))
        }
        #expect(try info(#","answers":true"#).answers == true)
        #expect(try info("").answers == nil)
    }

    @Test func nothingNeededAsShownBeforeTheServerAnswers() throws {
        let owed = try thread("{\(base),\"answerOwedBy\":\"you\"}")
        let settled = owed.applying(.noAnswer)
        #expect(settled.answerOwedBy == nil)
        // Nothing else about it changes.
        var same = settled
        same.answerOwedBy = .you
        #expect(same == owed)
        // Undo puts it back with the rest of the placement.
        var undone = settled
        undone.placement = owed.placement
        #expect(undone == owed)
        // Done is another thing: it leaves "You owe a reply" by its own rule, and is owed still.
        #expect(owed.applying(.done).answerOwedBy == .you)
        // Nobody owes a blocked sender an answer.
        #expect(owed.applying(.blockSender).answerOwedBy == nil)
    }

    private func make(
        _ id: String, _ side: AnswerOwedBy?, daysAgo: Double, inbox: String = "inb_1", done: Bool = false,
        category: UsualMailKit.Category = .conversation
    ) -> MailThread {
        MailThread(
            id: id, inboxId: inbox, subject: id, lastMessageAt: now.addingTimeInterval(-daysAgo * 86_400),
            category: category, done: done, answerOwedBy: side)
    }

    @Test func bothListsComeFromTheCopyTheLongestWaitingFirst() async throws {
        var waiting = make("snoozed", .you, daysAgo: 9)
        waiting.comeBackAt = now.addingTimeInterval(3600)
        var cameBack = make("came_back", .you, daysAgo: 5)
        cameBack.comeBackAt = now.addingTimeInterval(-60)
        var later = make("reply_later", .you, daysAgo: 8)
        later.stack = .replyLater
        var aside = make("set_aside", .you, daysAgo: 3)
        aside.stack = .setAside
        var screened = make("screened", .you, daysAgo: 7)
        screened.screened = true
        var trashed = make("trashed", .them, daysAgo: 7, done: true)
        trashed.trashed = true
        var nudgeLater = make("nudge_later", .them, daysAgo: 12)
        nudgeLater.stack = .replyLater
        let threads = [
            make("you_new", .you, daysAgo: 2), waiting, cameBack, later, aside, screened,
            make("you_b", .you, daysAgo: 6), make("you_a", .you, daysAgo: 6, inbox: "inb_2", category: .uncategorized),
            make("you_done", .you, daysAgo: 6, done: true), make("you_letter", .you, daysAgo: 6, category: .newsletter),
            make("nobody", nil, daysAgo: 6), make("newer_side", .unknown("both"), daysAgo: 6),
            make("them_new", .them, daysAgo: 4), make("them_done", .them, daysAgo: 10, done: true),
            make("them_bill", .them, daysAgo: 6, inbox: "inb_2", done: true, category: .invoice), trashed, nudgeLater,
        ]
        let local = try LocalStore()
        try await local.write { try $0.upsert(threads: threads) }
        let lists = try await local.lists(at: now)
        #expect(
            lists.answers(owedBy: .you, inbox: nil).map(\.id) == [
                "you_a", "you_b", "came_back", "set_aside", "you_new",
            ])
        #expect(lists.answers(owedBy: .them, inbox: nil).map(\.id) == ["them_done", "them_bill", "them_new"])
        #expect(lists.answers(owedBy: .you, inbox: "inb_2").map(\.id) == ["you_a"])
        #expect(lists.answers(owedBy: .them, inbox: "inb_1").map(\.id) == ["them_done", "them_new"])
        // Its time come, the snoozed one is back in its place.
        let laterOn = try await local.lists(at: now.addingTimeInterval(7200))
        #expect(laterOn.answers(owedBy: .you, inbox: nil).first?.id == "snoozed")
        // A done thread is in no other list, so it is found through this one.
        #expect(lists.thread(id: "them_done")?.id == "them_done")
        #expect(lists.everyThread.filter { $0.id == "them_done" }.count == 1)
        #expect(lists.everyThread.filter { $0.id == "them_new" }.count == 1)
    }

    @Test func theSamplesListsMatchItsCounts() async throws {
        let store = try await MailStore.sample()
        for inbox in [nil, "inb_northwind", "inb_harbor", "inb_personal"] {
            let counts = try #require(store.counts?.counts(for: inbox))
            for side in AnswerOwedBy.known {
                #expect(store.lists.answers(owedBy: side, inbox: inbox).count == counts.count(owedBy: side))
            }
        }
        #expect(store.lists.answers(owedBy: .you, inbox: nil).map(\.id) == ["thr_16"])
        #expect(store.lists.answers(owedBy: .them, inbox: nil).map(\.id) == ["thr_33", "thr_32"])
        #expect(store.hasAnswers)
    }

    @Test func aStoreKnowsItsServerHasAnswers() async throws {
        let store = try await makeStore(SampleServer())
        store.counts = Counts(all: ThreadCounts(), inboxes: [], version: 1)
        #expect(!store.hasAnswers)
        store.counts = Counts(all: ThreadCounts(answers: [.you: 0, .them: 0]), inboxes: [], version: 2)
        #expect(store.hasAnswers)
        store.counts = nil
        store.serverInfo = ServerInfo(name: "usual-mail", version: "0.4.0", apiVersion: 1, answers: true)
        #expect(store.hasAnswers)
        store.serverInfo = ServerInfo(name: "usual-mail", version: "0.3.0", apiVersion: 1)
        #expect(!store.hasAnswers)
    }

    @Test func aRefreshReadsBothListsWhenTheServerHasThem() async throws {
        var data = SampleData.bundled
        // One in a category this app doesn't know, not done: only the list brings it.
        var odd = data.threads[0]
        odd.id = "thr_answer_only"
        odd.category = .unknown("chore")
        odd.answerOwedBy = .them
        data.threads.append(odd)
        let server = SampleServer(data)
        let store = try await makeStore(server)
        await store.refresh()
        #expect(
            store.lists.answers(owedBy: .them, inbox: nil).map(\.id).sorted() == [
                "thr_32", "thr_33", "thr_answer_only",
            ])
        let asked = server.requests.compactMap(\.url).filter { $0.path == "/v1/answers" }
        #expect(asked.count == 2)
        #expect(asked.contains { $0.query?.contains("owedBy=you") == true })
        #expect(asked.contains { $0.query?.contains("owedBy=them") == true })

        // A server without them answers `not_found`, and the refresh goes on.
        var before = SampleData.bundled
        before.counts.all.answers = nil
        let plain = try await makeStore(SampleServer(before), local: LocalStore())
        await plain.refresh()
        #expect(plain.problem == nil && !plain.lists.home.isEmpty)
        #expect(plain.lists.answers(owedBy: .them, inbox: nil).isEmpty)
    }

    @Test func aRefreshLearnsWhichDoneThreadsWereAnsweredMeanwhile() async throws {
        let server = SampleServer()
        let store = try await makeStore(server)
        await store.refresh()
        #expect(store.lists.answers(owedBy: .them, inbox: nil).map(\.id) == ["thr_33", "thr_32"])
        // Answered while this device heard nothing: no event, and the thread is in no list any more.
        _ = server.change("thr_33") { $0.answerOwedBy = nil }
        await store.refresh()
        #expect(store.lists.answers(owedBy: .them, inbox: nil).map(\.id) == ["thr_32"])
        // The thread itself stays, as done threads do, with its messages.
        #expect(try await store.local.thread(id: "thr_33") != nil)

        // A server that doesn't answer for the list says nothing about it.
        server.state.withLock { $0.data.counts.all.answers = nil }
        _ = server.change("thr_32") { $0.answerOwedBy = nil }
        await store.refresh()
        #expect(store.lists.answers(owedBy: .them, inbox: nil).map(\.id) == ["thr_32"])
    }

    @Test func aThreadThatChangedDuringARefreshKeepsItsWord() async throws {
        let local = try await LocalStore.sample()
        var data = SampleData.bundled
        data.threads.removeAll { $0.id == "thr_32" || $0.id == "thr_33" }
        var snapshot = LocalStoreReconcileTests.snapshot(data)
        snapshot.answersComplete = true
        let fetched = snapshot
        // Its event came while the lists were on their way, so the list may simply be older than it.
        try await local.write { try $0.reconcile(fetched, keeping: RefreshKeep(threads: ["thr_32"])) }
        let lists = try await local.lists(at: now)
        #expect(lists.answers(owedBy: .them, inbox: nil).map(\.id) == ["thr_32"])
    }

    @Test func nothingNeededTakesItOffTheListAndUndoPutsItBack() async throws {
        let store = try await MailStore.sample(keepsActions: true)
        await store.perform(.noAnswer, on: ["thr_33"])
        #expect(store.lists.answers(owedBy: .them, inbox: nil).map(\.id) == ["thr_32"])
        #expect(store.lastAction?.action == .noAnswer)
        await store.undoLastAction()
        #expect(store.lists.answers(owedBy: .them, inbox: nil).map(\.id) == ["thr_33", "thr_32"])
    }

    @Test func anOlderCopyKeepsItsThreads() throws {
        let database = try DatabaseQueue()
        try LocalSchema.migrator.migrate(database, upTo: "v5")
        let stored = make("thr_kept", nil, daysAgo: 1)
        try database.write { db in
            try db.execute(
                sql: """
                    INSERT INTO thread (id, inboxId, category, screened, done, lastMessageAt, trashed, version, json)
                    VALUES (?, ?, 'conversation', 0, 0, ?, 0, 1, ?)
                    """,
                arguments: [
                    stored.id, stored.inboxId, stored.lastMessageAt.timeIntervalSince1970,
                    try StoredJSON.encode(stored),
                ])
        }
        try LocalSchema.migrator.migrate(database)
        let home = try database.read { try LocalReader(db: $0).home(at: now, inboxId: nil) }
        #expect(home == [stored])
        // The server's copy of the same version, which now says who owes an answer, takes its place.
        var owed = stored
        owed.answerOwedBy = .you
        let list = try database.write { db in
            try LocalWriter(db: db).upsert(threads: [owed])
            return try LocalReader(db: db).answers(owedBy: .you, at: now)
        }
        #expect(list == [owed])
    }
}
