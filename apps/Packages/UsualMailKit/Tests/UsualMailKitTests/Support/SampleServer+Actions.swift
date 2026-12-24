import Foundation

@testable import UsualMailKit

/// The stand-in server's actions (docs/contract.md, "Actions"): each named thread changed at once, with a record a
/// person can undo, and proposals answered. Since 0.4.0 (`State.bulk`) what one call did to several threads is a batch,
/// taken back with one call.
extension SampleServer {
    /// The actions' routes, or nil for any other.
    func actionsReply(method: String, parts: [String], body: Data) throws -> StubReply? {
        guard method == "POST", parts.starts(with: ["v1", "actions"]) else { return nil }
        switch Array(parts.dropFirst(2)) {
        case []:
            return act(try MailJSON.decoder().decode(ActInput.self, from: body))
        case ["approve"], ["reject"]:
            let ids = try JSONDecoder().decode([String: [String]].self, from: body)["actionIds"] ?? []
            return .json(answer(ids, approve: parts[2] == "approve"))
        case ["undo"] where state.withLock(\.bulk):
            return .json(undo(batch: try JSONDecoder().decode([String: String].self, from: body)["batch"] ?? ""))
        case let rest where rest.count == 2 && rest[1] == "undo":
            return .json(undo(rest[0]))
        default:
            return nil
        }
    }

    /// Of several threads, one that went to the trash or left the mailbox meanwhile is left as it is; with none left to
    /// act on, `conflict`.
    private func act(_ input: ActInput) -> StubReply {
        state.withLock { state in
            var records: [ActionRecord] = []
            let several = state.bulk && input.threadIds.count > 1
            let named = several ? input.threadIds.filter { !SampleServer.isGone($0, in: state) } : input.threadIds
            if several, named.isEmpty {
                return .error("conflict", "None of these mails is there any more.", status: 409)
            }
            state.nextID += 1
            let batch = several ? "bat_\(state.nextID)" : nil
            for id in named {
                guard let index = state.data.threads.firstIndex(where: { $0.id == id }) else { continue }
                let thread = state.data.threads[index]
                let changed = thread.applying(input.action)
                let blocked = SampleServer.isBlocked(thread.senderKey, in: state)
                // A no-op records nothing.
                guard changed != thread || (input.action == .blockSender && !blocked) else { continue }
                state.nextID += 1
                let record = ActionRecord(
                    id: "act_\(state.nextID)", threadId: id, inboxId: thread.inboxId, action: input.action,
                    actor: .person(deviceId: "dev_test"), reason: input.reason, state: .applied, at: state.data.now,
                    undoable: true, batch: batch)
                state.before[record.id] = thread.placement
                state.data.threads[index] = changed
                state.data.threads[index].version += 1
                state.data.actions.append(record)
                records.append(record)
                if let key = thread.senderKey, SenderStanding(input.action) != nil {
                    state.blockedBefore[record.id] = blocked
                    SampleServer.setBlocked(key, input.action == .blockSender, in: &state)
                }
                // Letting a sender in lets in every screened thread of theirs in the inbox.
                if input.action == .allowSender, let sender = SampleServer.sender(of: id, in: state.data) {
                    for other in state.data.threads.indices
                    where state.data.threads[other].screened && state.data.threads[other].inboxId == thread.inboxId
                        && SampleServer.sender(of: state.data.threads[other].id, in: state.data) == sender
                    {
                        state.data.threads[other].screened = false
                        state.data.threads[other].version += 1
                    }
                }
                // `read` and `unread` set every message in the thread.
                if input.action == .read || input.action == .unread {
                    for message in state.data.messages.indices where state.data.messages[message].threadId == id {
                        state.data.messages[message].unread = input.action == .unread
                    }
                }
            }
            let threads = state.data.threads.filter { input.threadIds.contains($0.id) }
            return .json(ActResult(records: records, threads: threads, teach: state.teach))
        }
    }

    private static func isGone(_ id: String, in state: State) -> Bool {
        state.data.threads.first { $0.id == id }?.trashed ?? true
    }

    /// Takes back every action of a batch that still stands, the last first, but on the threads something else changed
    /// since.
    private func undo(batch: String) -> UndoBatchResult {
        state.withLock { state in
            var result = UndoBatchResult(undone: 0)
            for index in state.data.actions.indices.reversed() {
                let record = state.data.actions[index]
                guard record.batch == batch, record.state == .applied else { continue }
                guard !state.changedSince.contains(record.threadId),
                    let thread = state.data.threads.firstIndex(where: { $0.id == record.threadId })
                else {
                    result.left.append(record.threadId)
                    continue
                }
                state.data.actions[index].state = .undone
                state.data.actions[index].undoable = false
                state.data.actions[index].undoneAt = state.data.now
                state.data.actions[index].version += 1
                if let placement = state.before[record.id] { state.data.threads[thread].placement = placement }
                if let chosen = state.chosenBefore[record.id] {
                    state.data.threads[thread].categorizedBy = chosen.by
                    state.data.threads[thread].categorizedByActor = chosen.actor
                }
                state.data.threads[thread].version += 1
                result.undone += 1
            }
            return result
        }
    }

    /// The events the server sends about a batch: each of its threads and records as it is now.
    func events(of batch: String) -> [MailEvent] {
        let data = data
        return data.actions.filter { $0.batch == batch }.flatMap { record in
            data.threads.filter { $0.id == record.threadId }.map(MailEvent.threadChanged) + [.actionRecorded(record)]
        }
    }

    private func undo(_ id: String) -> ActResult {
        state.withLock { state in
            guard let index = state.data.actions.firstIndex(where: { $0.id == id }) else {
                return ActResult(records: [])
            }
            var record = state.data.actions[index]
            record.state = .undone
            record.undoable = false
            record.undoneAt = state.data.now
            record.version += 1
            state.data.actions[index] = record
            var threads: [MailThread] = []
            if let thread = state.data.threads.firstIndex(where: { $0.id == record.threadId }) {
                if let key = state.data.threads[thread].senderKey, let blocked = state.blockedBefore[id] {
                    SampleServer.setBlocked(key, blocked, in: &state)
                }
                if let placement = state.before[id] {
                    state.data.threads[thread].placement = placement
                    // Undoing a categorize makes whoever undid it the decider.
                    if case .categorize = record.action { state.data.threads[thread].categorizedBy = .person }
                    state.data.threads[thread].version += 1
                }
                threads.append(state.data.threads[thread])
            }
            let teach = record.actor.kind == "person" ? nil : state.teach
            return ActResult(records: [record], threads: threads, teach: teach)
        }
    }

    private func answer(_ ids: [String], approve: Bool) -> ActResult {
        state.withLock { state in
            var records: [ActionRecord] = []
            var threads: [MailThread] = []
            for id in ids {
                guard let index = state.data.actions.firstIndex(where: { $0.id == id }) else { continue }
                state.data.actions[index].state = approve ? .applied : .rejected
                state.data.actions[index].undoable = approve
                state.data.actions[index].version += 1
                if approve { state.data.actions[index].at = state.data.now }
                let record = state.data.actions[index]
                records.append(record)
                if let thread = state.data.threads.firstIndex(where: { $0.id == record.threadId }) {
                    if approve {
                        state.before[record.id] = state.data.threads[thread].placement
                        state.data.threads[thread] = state.data.threads[thread].applying(
                            record.action, by: CategorySource(record.actor))
                        state.data.threads[thread].version += 1
                    }
                    threads.append(state.data.threads[thread])
                }
            }
            return ActResult(records: records, threads: threads)
        }
    }
}
