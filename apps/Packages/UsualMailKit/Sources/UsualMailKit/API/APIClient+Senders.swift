import Foundation

// The blocked senders' routes (docs/contract.md, "Blocked senders"): `senders` and `allowSender` in `core/src/api.ts`;
// unsubscribing from a sender (docs/contract.md, "Unsubscribing"): `unsubscribe`; and a sender's mail as a whole
// (docs/contract-senders.md). All are a person's: an agent's token is answered `needs_person`.

extension APIClient {
    /// `GET /v1/senders?state=blocked`: one page of the senders blocked in the inboxes asked for (`inboxId`, or every
    /// inbox), the newest block first. Pass `nextCursor` back as `cursor` for the next page.
    public func senders(_ query: ListQuery = ListQuery()) async throws -> Page<BlockedSender> {
        try await send(request(.get, "/v1/senders", query: [("state", "blocked")] + Self.listQuery(query)))
    }

    /// `POST /v1/senders/allow`: lets the sender in (unblocks them), as `allow_sender` on their newest thread that isn't
    /// trashed or gone. The answer has that one record and the threads it changed; `records` is empty when no such
    /// thread is left or the sender was already let in, and then there is nothing to undo.
    public func allowSender(inboxId: String, address: String) async throws -> ActResult {
        let body = SenderBody(SenderKey(inboxId: inboxId, address: address))
        return try await send(request(.post, "/v1/senders/allow", body: body))
    }

    /// `POST /v1/senders/block`: blocks the sender, the same way. `records` is empty when none of their mail is left to
    /// record it on, or they were blocked already.
    public func blockSender(_ sender: SenderKey) async throws -> ActResult {
        try await send(request(.post, "/v1/senders/block", body: SenderBody(sender)))
    }

    private struct SenderBody: Encodable {
        var inboxId: String
        var address: String

        init(_ sender: SenderKey) {
            inboxId = sender.inboxId
            address = sender.address
        }
    }

    /// `POST /v1/threads/:id/unsubscribe`, no body: asks the thread's sender to stop sending, in the background, the
    /// cheapest way their mail offers. The answer is the request, `working` at first; `unsubscribe.changed` brings the
    /// rest. Asking again starts over, unless one is still working, which is answered as it is. It blocks nobody (the
    /// app does `block_sender` too); `invalid` for a thread with no sender.
    public func unsubscribe(threadId: String) async throws -> Unsubscribe {
        try await send(request(.post, "/v1/threads/\(Self.segment(threadId))/unsubscribe"))
    }

    // MARK: A sender's mail as a whole

    /// How much a sender has sent an inbox. Every count is 0 for an address it never heard from.
    public func senderMail(_ sender: SenderKey) async throws -> SenderMail {
        try await send(request(.get, "/v1/senders/mail", query: Self.senderQuery(sender)))
    }

    /// The threads a sender began, newest first: done, screened, stacked and snoozed ones too.
    public func senderThreads(_ sender: SenderKey, cursor: String? = nil, limit: Int? = nil) async throws
        -> Page<MailThread>
    {
        let page = Self.listQuery(ListQuery(cursor: cursor, limit: limit))
        return try await send(request(.get, "/v1/senders/threads", query: Self.senderQuery(sender) + page))
    }

    /// Does `action` to every thread of a sender's that it would change, and answers once all of it is done here. What
    /// changed comes as events.
    public func act(_ action: SenderAction, onAllFrom sender: SenderKey) async throws -> SenderActResult {
        struct Body: Encodable {
            var inboxId: String
            var address: String
            var action: ActionInput
        }
        let body = Body(inboxId: sender.inboxId, address: sender.address, action: action.action)
        var request = try request(.post, "/v1/senders/actions", body: body)
        request.timeoutInterval = Self.longWork
        return try await send(request)
    }

    /// Takes back what one call did to several threads (`ActionRecord.batch`), as far as nothing changed them since.
    public func undo(batch: String) async throws -> UndoBatchResult {
        var request = try request(.post, "/v1/actions/undo", body: ["batch": batch])
        request.timeoutInterval = Self.longWork
        return try await send(request)
    }

    /// How long the server may take over thousands of mails before the request is given up. It goes on by itself then.
    static let longWork: TimeInterval = 600

    private static func senderQuery(_ sender: SenderKey) -> [(String, String)] {
        [("inboxId", sender.inboxId), ("address", sender.address)]
    }
}
