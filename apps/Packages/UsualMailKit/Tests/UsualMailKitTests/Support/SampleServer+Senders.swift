import Foundation
import Testing

@testable import UsualMailKit

/// The stand-in server's blocked senders and unsubscribing (docs/contract.md, "Blocked senders", "Unsubscribing"):
/// `GET /v1/senders?state=blocked` lists the sample's blocked senders and those `block_sender` blocked since, the newest
/// block first, each with the newest unsubscribe asked for them; `POST /v1/threads/:id/unsubscribe` answers a request,
/// `working`, one per sender and inbox (asking again starts over, unless one is still working), blocking nobody, and
/// `invalid` for a thread without a sender. Tests move a request on with `moveUnsubscribe`, as the server's work would,
/// and send the copy as `unsubscribe.changed`. Since 0.4.0 (`State.bulk`) also a sender's mail as a whole
/// (docs/contract-senders.md): how much it is, their threads, one action for all of it, and letting them in or blocking
/// them by address.
extension SampleServer {
    /// The senders' routes, or nil for any other.
    func sendersReply(method: String, parts: [String], query: [String: String], body: Data) throws -> StubReply? {
        if method == "GET", parts == ["v1", "senders"] {
            return .json(Page(items: blocked()))
        }
        if state.withLock(\.bulk), parts.count == 3, parts.starts(with: ["v1", "senders"]) {
            if method == "GET" {
                let key = SenderKey(inboxId: query["inboxId"] ?? "", address: query["address"] ?? "")
                switch parts[2] {
                case "mail": return .json(senderMail(key))
                case "threads": return .json(page(listed(data.threads.filter { $0.senderKey == key }), query))
                default: return nil
                }
            }
            struct Named: Decodable {
                var inboxId: String
                var address: String
                var action: ActionInput?
            }
            let named = try MailJSON.decoder().decode(Named.self, from: body)
            let key = SenderKey(inboxId: named.inboxId, address: named.address)
            switch parts[2] {
            case "actions": return .json(act(try #require(named.action), onAllFrom: key))
            case "allow": return .json(decide(.allowSender, about: key))
            case "block": return .json(decide(.blockSender, about: key))
            default: return nil
            }
        }
        if method == "POST", parts.count == 4, parts[0] == "v1", parts[1] == "threads", parts[3] == "unsubscribe" {
            return unsubscribe(threadId: parts[2])
        }
        return nil
    }

    /// The newest request asked for a sender, if any.
    func unsubscribe(for key: SenderKey) -> Unsubscribe? {
        state.withLock { $0.unsubscribes[key] }
    }

    /// Moves a sender's request on as the server's work would (raising its version) and returns the new copy, for
    /// events.
    func moveUnsubscribe(_ key: SenderKey, _ change: (inout Unsubscribe) -> Void) -> Unsubscribe {
        state.withLock { state in
            var unsubscribe = state.unsubscribes[key]!
            change(&unsubscribe)
            unsubscribe.version += 1
            unsubscribe.updatedAt = state.data.now
            state.unsubscribes[key] = unsubscribe
            return unsubscribe
        }
    }

    static func isBlocked(_ key: SenderKey?, in state: State) -> Bool {
        state.data.blockedSenders.contains { $0.id == key }
    }

    /// Puts a sender on the server's list as blocked now by this device, or takes them off it.
    static func setBlocked(_ key: SenderKey, _ blocked: Bool, in state: inout State) {
        state.data.blockedSenders.removeAll { $0.id == key }
        guard blocked else { return }
        state.data.blockedSenders.append(
            BlockedSender(
                inboxId: key.inboxId, address: key.address, blockedAt: state.data.now,
                blockedBy: .person(deviceId: "dev_test")))
    }

    /// A sender counted from the threads they began, trashed ones left out.
    func senderMail(_ key: SenderKey) -> SenderMail {
        state.withLock { SampleServer.senderMail(key, in: $0) }
    }

    private static func senderMail(_ key: SenderKey, in state: State) -> SenderMail {
        let threads = state.data.threads.filter { $0.senderKey == key && !$0.trashed }
        let ids = Set(threads.map(\.id))
        let wrote = state.data.messages.filter {
            ids.contains($0.threadId) && $0.from.email.lowercased() == key.address
        }.sorted { $0.date < $1.date }
        let blocked = isBlocked(key, in: state)
        return SenderMail(
            inboxId: key.inboxId, address: key.address, name: wrote.last?.from.name,
            standing: blocked ? .blocked : threads.contains(where: \.screened) ? .new : .letIn, threads: threads.count,
            open: threads.filter { !$0.done }.count, unread: threads.filter(\.unread).count, messages: wrote.count,
            firstAt: wrote.first?.date, lastAt: wrote.last?.date, unsubscribe: state.unsubscribes[key])
    }

    /// Every thread of theirs the action would change, as one batch.
    private func act(_ action: ActionInput, onAllFrom key: SenderKey) -> SenderActResult {
        state.withLock { state in
            state.nextID += 1
            let batch = "bat_\(state.nextID)"
            var changed = 0
            for index in state.data.threads.indices {
                let thread = state.data.threads[index]
                guard thread.senderKey == key, !thread.trashed, thread.applying(action) != thread else { continue }
                SampleServer.record(action, on: index, batch: batch, in: &state)
                changed += 1
            }
            return SenderActResult(
                batch: changed > 0 ? batch : nil, changed: changed, sender: SampleServer.senderMail(key, in: state))
        }
    }

    /// Lets a sender in or blocks them: recorded on their newest thread, done to every one; without a thread, or when
    /// they stand so already, nothing is recorded.
    private func decide(_ action: ActionInput, about key: SenderKey) -> ActResult {
        state.withLock { state in
            let standing = SampleServer.senderMail(key, in: state).standing
            guard standing != SenderStanding(action) else { return ActResult(records: []) }
            SampleServer.setBlocked(key, action == .blockSender, in: &state)
            let theirs = state.data.threads.indices.filter {
                state.data.threads[$0].senderKey == key && !state.data.threads[$0].trashed
            }.sorted { state.data.threads[$0].lastMessageAt > state.data.threads[$1].lastMessageAt }
            guard let newest = theirs.first else { return ActResult(records: []) }
            let record = SampleServer.record(action, on: newest, in: &state)
            state.blockedBefore[record.id] = standing == .blocked
            for index in theirs.dropFirst() {
                state.data.threads[index] = state.data.threads[index].applying(action)
                state.data.threads[index].version += 1
            }
            return ActResult(records: [record], threads: theirs.map { state.data.threads[$0] })
        }
    }

    @discardableResult
    static func record(
        _ action: ActionInput, on index: Int, by actor: Doer = .person(deviceId: "dev_test"), batch: String? = nil,
        in state: inout State
    ) -> ActionRecord {
        let thread = state.data.threads[index]
        state.nextID += 1
        let record = ActionRecord(
            id: "act_\(state.nextID)", threadId: thread.id, inboxId: thread.inboxId, action: action,
            actor: actor, state: .applied, at: state.data.now, undoable: true, batch: batch)
        state.before[record.id] = thread.placement
        state.chosenBefore[record.id] = (thread.categorizedBy, thread.categorizedByActor)
        state.data.threads[index] = thread.applying(action, by: CategorySource(actor))
        if case .categorize = action { state.data.threads[index].categorizedByActor = actor }
        state.data.threads[index].version += 1
        state.data.actions.append(record)
        return record
    }

    private func blocked() -> [BlockedSender] {
        state.withLock { state in
            BlockedSenderList(
                state.data.blockedSenders.map { sender in
                    var sender = sender
                    sender.unsubscribe = state.unsubscribes[sender.id]
                    return sender
                }
            ).items
        }
    }

    private func unsubscribe(threadId: String) -> StubReply {
        state.withLock { state in
            guard let thread = state.data.threads.first(where: { $0.id == threadId }) else {
                return .error("not_found", "No thread", status: 404)
            }
            guard let sender = thread.sender else {
                return .error("invalid", "This thread has no sender to unsubscribe from.", status: 400)
            }
            let key = SenderKey(inboxId: thread.inboxId, address: sender)
            if let working = state.unsubscribes[key], working.state == .working { return .json(working) }
            let unsubscribe = Unsubscribe(
                inboxId: thread.inboxId, address: sender.lowercased(), threadId: threadId, state: .working,
                askedAt: state.data.now, updatedAt: state.data.now,
                version: (state.unsubscribes[key]?.version ?? 0) + 1)
            state.unsubscribes[key] = unsubscribe
            return .json(unsubscribe)
        }
    }
}
