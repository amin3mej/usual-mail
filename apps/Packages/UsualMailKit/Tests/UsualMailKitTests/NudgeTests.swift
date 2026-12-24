import Foundation
import Testing

@testable import UsualMailKit

/// Answering from To reply's lists of answers owed (docs/contract-answers.md): a nudge answers the inbox's own mail
/// nobody has answered, and a mail that wasn't opened since its newest came is asked for first.
@MainActor
struct NudgeTests {
    @Test func aNudgeAnswersTheInboxsOwnNewestMailToEveryoneItWentTo() async throws {
        var data = SampleData.bundled
        // Quay Properties wrote first (msg_9a) and the inbox last (msg_9b), with a copy to the shop's accountant.
        let last = try #require(data.messages.firstIndex { $0.id == "msg_9b" })
        let accountant = Address(name: "Joost Bakker", email: "joost@bakkertax.example")
        data.messages[last].cc = [accountant]
        let local = try await LocalStore.sample(data)
        let store = try await makeStore(SampleServer(data), local: local)
        await store.loadFromDisk()

        let nudge = await composer(.nudge(threadId: "thr_9"), store)
        #expect(nudge.phase == .writing && nudge.original?.id == "msg_9b" && nudge.inReplyToMessageId == "msg_9b")
        #expect(nudge.to.map(\.email) == ["office@quayproperties.example"] && nudge.cc == [accountant])
        #expect(nudge.from == "founder@harborpine.example" && nudge.subject == "Re: Lease renewal")
        #expect(nudge.body.isEmpty && nudge.quote)
        // A plain reply answers theirs, as on the open mail.
        let reply = await composer(.reply(threadId: "thr_9"), store)
        #expect(reply.original?.id == "msg_9a")
        // Asked again it is the same composer; it isn't the reply's.
        #expect(ComposeTarget.nudge(threadId: "thr_9") == .nudge(threadId: "thr_9"))
        #expect(ComposeTarget.nudge(threadId: "thr_9") != .reply(threadId: "thr_9", all: true))
    }

    @Test func aMailNotOpenedSinceItsNewestCameIsAskedForFirst() async throws {
        let server = SampleServer()
        let store = try await makeStore(server)
        await store.loadFromDisk()
        // The device heard of a newer mail in the thread, as an event says it, and hasn't its message.
        var thread = try #require(store.lists.thread(id: "thr_16"))
        thread.lastMessageAt = thread.lastMessageAt.addingTimeInterval(86_400)
        thread.version += 1
        await store.receive(.threadChanged(thread))
        let before = server.requests.count
        let stale = await composer(.reply(threadId: "thr_16"), store)
        #expect(stale.phase == .writing)
        #expect(server.requests.dropFirst(before).contains { $0.url?.path == "/v1/threads/thr_16" })

        // One whose newest message is here is answered at once.
        let count = server.requests.count
        let current = await composer(.nudge(threadId: "thr_33"), store)
        #expect(current.to.map(\.email) == ["lea@lindenhof.example"])
        #expect(!server.requests.dropFirst(count).contains { $0.url?.path == "/v1/threads/thr_33" })
    }
}
