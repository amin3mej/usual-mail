import Foundation

extension MailStore {
    /// Does `action` to threads as the person. The threads change on screen at once; the server's answer, which
    /// carries every named thread as it is now, replaces them, and a refusal takes the change back. The server
    /// may answer a correction with a teach prompt.
    public func perform(_ action: ActionInput, on threadIDs: [String], reason: String? = nil) async {
        await act(action, on: threadIDs, reason: reason, asked: true)
    }

    /// `perform` for an action on several threads at once that a change elsewhere can make the server refuse (a task's
    /// check on its notification group, one of whose mails was trashed or removed meanwhile): the server's conflict
    /// for it shows `refusedWords` rather than its own, which name an internal id, and the copy is refreshed so the
    /// lists show what changed (the last check of 2026-12-05). Every other error keeps its own words (the final
    /// review of that day).
    public func perform(_ action: ActionInput, on threadIDs: [String], refusedWords: String) async {
        await act(action, on: threadIDs, reason: nil, asked: true, refusedWords: refusedWords)
    }

    /// Marks a thread read because the person opened it. It shows at once like any action, but it isn't offered
    /// as the last action to undo, asks no teach question, and an unreachable server takes it back quietly. Nothing
    /// is done while `markRead(opening:)` is already marking it.
    func markRead(_ threadID: String) async {
        guard !readsOnTheirWay.contains(threadID) else { return }
        await act(.read, on: [threadID], reason: nil, asked: false)
    }

    /// Marks threads read because the person opened them together: a notification group's row, which stands for every
    /// thread in the group (docs/contract.md, "Notification groups"); or ticked a Notifications row seen. One action for
    /// all of them, done as opening one thread does it: shown at once, not offered to undo, no teach question, taken
    /// back quietly when the server can't be reached. Opening one of them meanwhile (`open(threadID:)`, the row's
    /// newest) doesn't mark it a second time.
    public func markRead(opening threadIDs: [String]) async {
        let ids = threadIDs.filter { !readsOnTheirWay.contains($0) }
        guard !ids.isEmpty else { return }
        readsOnTheirWay.formUnion(ids)
        await act(.read, on: ids, reason: nil, asked: false)
        readsOnTheirWay.subtract(ids)
    }

    /// Marks threads unread again as `markRead(opening:)` marks them read: a Notifications row's seen tick taken back
    /// (owner's words of 2026-11-20). One action for all of them, shown at once, not offered to undo, no teach question,
    /// taken back quietly when the server can't be reached. The row menu's "Mark as unread" is the person's own action
    /// instead (`perform`), with its undo.
    public func markUnread(_ threadIDs: [String]) async {
        await act(.unread, on: threadIDs, reason: nil, asked: false)
    }

    /// How many threads one request names at most, as the server takes them. More go in several, one after another.
    static let actAtOnce = 200

    /// `asked` is false for what the app does on the person's behalf, such as marking an opened thread read. `words`
    /// are the undo strip's, when the action's own don't fit (`RecentAction.words`). Returns whether the server took
    /// all of it. Of what goes in several requests, those the server took stand when a later one fails, and are one
    /// step of undo.
    @discardableResult
    func act(
        _ action: ActionInput, on threadIDs: [String], reason: String?, asked: Bool, words: String? = nil,
        refusedWords: String? = nil
    ) async -> Bool {
        let ids = threadIDs.eachOnce
        guard !ids.isEmpty else { return false }
        let order = asked ? askBegan() : 0
        defer { if asked { askEnded() } }
        let token = UUID()
        var threads = await currentThreads(ids: ids)
        let before = threads.mapValues(\.placement)
        // Letting a sender in or blocking them changes every thread of theirs in that inbox; show it on all of them
        // at once. The server answers with the named threads; the others are confirmed by their events.
        let siblings = senderSiblings(of: threads, for: action)
        if !siblings.isEmpty { threads.merge(await currentThreads(ids: siblings)) { named, _ in named } }
        let standings = senderPages.decide(action, about: Set(threads.values.compactMap(\.senderKey)))
        var waiting = ids + siblings
        await save(threads: waiting.compactMap { show(action, on: threads[$0], token: token) })
        await reloadLists()

        var undoable: [ActionRecord] = []
        var refusal: (any Error)?
        for start in stride(from: 0, to: ids.count, by: Self.actAtOnce) {
            let part = Array(ids[start..<min(start + Self.actAtOnce, ids.count)])
            do {
                let result = try await client.act(ActInput(threadIds: part, action: action, reason: reason))
                let last = start + part.count == ids.count
                let settled = settle(last ? waiting : part, token: token, with: result.threads)
                waiting.removeFirst(last ? waiting.count : part.count)
                let records = result.records.map { pendingRecords.serverSent($0, for: $0.id) }
                for record in records {
                    if let placement = before[record.threadId] { undoSnapshots[record.id] = placement }
                    if let sender = threads[record.threadId]?.senderKey, let standing = standings[sender] {
                        standingsBefore[record.id] = (sender, standing)
                    }
                }
                await save(threads: settled, actions: records)
                undoable += records.filter { $0.state == .applied && $0.undoable }
                if asked { show(result.teach) }
            } catch {
                refusal = error
                break
            }
        }
        if asked, refusal == nil || !undoable.isEmpty {
            remember(
                undoable.isEmpty ? nil : RecentAction(action: action, records: undoable, words: words), order: order)
        }
        guard let refusal else {
            await reloadLists()
            return true
        }
        let named = waiting.count - siblings.count
        await save(threads: waiting.compactMap { pendingThreads.refused(token, for: $0) })
        senderPages.take(standings)
        report(refusal, of: action, count: named, order: order, asked: asked, refusedWords: refusedWords)
        await reloadLists()
        return false
    }

    /// Puts `action` on top of a thread. Returns what to show.
    func show(_ action: ActionInput, on thread: MailThread?, token: UUID) -> MailThread? {
        guard let thread else { return nil }
        return pendingThreads.add({ $0.applying(action) }, to: thread.id, current: thread, token: token)
    }

    /// Why an action didn't happen: as any problem, and, when the person asked for it, for the strip to say
    /// (`refusedAsk`).
    func report(
        _ refusal: any Error, of action: ActionInput, count: Int, order: Int, asked: Bool, refusedWords: String? = nil,
        sender: String? = nil, byRule: Bool = false
    ) {
        let code = (refusal as? APIError)?.code
        // Only the server's conflict for a thread removed or trashed meanwhile (its `assertActionable`); any other
        // error (rate limited, a proxy's 502 while a server restarts, not paired) keeps its own words.
        let changed = code == .conflict ? refusedWords : nil
        if let changed {
            problem = Problem(message: changed)
        } else {
            report(refusal, quietlyIfOffline: !asked)
        }
        // The copy names a thread the server doesn't: it is behind.
        if changed != nil || (asked && code == .notFound) { Task { await self.refresh() } }
        guard asked, !(refusal is CancellationError), code != .unauthorized else { return }
        let reason: RefusedAsk.Reason =
            if let changed {
                .changed(changed)
            } else if (refusal as? APIError)?.isOffline == true {
                .offline
            } else {
                .server(refusal.localizedDescription)
            }
        refusedAsk = RefusedAsk(
            id: order, action: action, count: count, reason: reason, sender: sender, byRule: byRule)
    }

    /// Undoes an applied action. The record shows as undone at once; for the person's own actions the thread
    /// goes back at once too. Undoing a rule's or an agent's action may bring a teach prompt. Returns how it went.
    @discardableResult
    public func undo(_ record: ActionRecord) async -> UndoneStep.Outcome {
        let token = UUID()
        await showUndone(
            [record], of: record.action, from: undoSnapshots[record.id].map { [record.threadId: $0] } ?? [:],
            token: token)

        do {
            let result = try await client.undo(actionId: record.id)
            let records = settle(records: [record.id], token: token, with: result.records)
            let threads = settle([record.threadId], token: token, with: result.threads)
            forgetUndone(record.id)
            forgetFromLastAction(record)
            await save(threads: threads, actions: records)
            show(result.teach)
        } catch {
            let restoredRecord = pendingRecords.refused(token, for: record.id)
            let restoredThread = pendingThreads.refused(token, for: record.threadId)
            await save(threads: [restoredThread].compactMap { $0 }, actions: [restoredRecord].compactMap { $0 })
            let code = (error as? APIError)?.code
            // The server knows nothing of it any more, as after its inbox was disconnected.
            if code != .notFound { report(error) }
            await reloadLists()
            return code == .conflict || code == .notFound ? .tooLate : .failed
        }
        await reloadLists()
        return .undone
    }

    /// Shows these records of `action` as undone, and the threads back where they were (`before`, by thread).
    func showUndone(
        _ records: [ActionRecord], of action: ActionInput, from before: [String: ThreadPlacement], token: UUID
    ) async {
        let now = clock()
        let shownRecords = records.map { record in
            pendingRecords.add(
                { record in
                    var record = record
                    record.state = .undone
                    record.undoneAt = now
                    record.undoable = false
                    return record
                }, to: record.id, current: record, token: token)
        }
        // Undoing a categorize puts the category back and makes the person, who undid it, its decider.
        let recategorized = if case .categorize = action { true } else { false }
        let shownThreads = await currentThreads(ids: Array(before.keys)).values.compactMap { thread in
            before[thread.id].map { placement in
                pendingThreads.add(
                    { thread in
                        var thread = thread
                        thread.placement = placement
                        if recategorized {
                            thread.categorizedBy = .person
                            thread.categorizedByActor = nil
                        }
                        return thread
                    }, to: thread.id, current: thread, token: token)
            }
        }
        await save(threads: shownThreads, actions: shownRecords)
        await reloadLists()
    }

    /// Says yes to proposals: each shows as applied, and its thread as changed, at once.
    public func approve(_ records: [ActionRecord]) async {
        await answer(records, approving: true)
    }

    /// Says no to proposals: each shows as rejected at once and its thread stays as it is.
    public func reject(_ records: [ActionRecord]) async {
        await answer(records, approving: false)
    }

    /// Answers the teach prompt. Yes creates the rule, which is stored with the inbox's other rules.
    public func answerTeach(accept: Bool) async {
        guard let prompt = teachPrompt else { return }
        teachPrompt = nil
        do {
            if let rule = try await client.answerTeach(id: prompt.id, accept: accept) {
                await write(RefreshKeep(rules: [rule.id])) { try $0.upsert(rules: [rule]) }
                await reloadLists()
            }
        } catch {
            if prompt.expiresAt > clock() { teachPrompt = prompt }
            report(error)
        }
    }

    /// Shows a teach prompt unless it has already expired.
    func show(_ teach: TeachPrompt?) {
        guard let teach, teach.expiresAt > clock() else { return }
        teachPrompt = teach
    }

    private func answer(_ records: [ActionRecord], approving: Bool) async {
        let proposals = records.filter { $0.state == .proposed }
        guard !proposals.isEmpty else { return }
        let token = UUID()
        var shownRecords: [ActionRecord] = []
        var shownThreads: [MailThread] = []
        for record in proposals {
            shownRecords.append(
                pendingRecords.add(
                    { record in
                        var record = record
                        record.state = approving ? .applied : .rejected
                        record.undoable = approving
                        return record
                    }, to: record.id, current: record, token: token))
            if approving, let current = await currentThread(id: record.threadId) {
                // A proposed category keeps its proposer as the decider.
                let (action, source) = (record.action, CategorySource(record.actor))
                shownThreads.append(
                    pendingThreads.add(
                        { $0.applying(action, by: source) }, to: record.threadId, current: current, token: token))
            }
        }
        await save(threads: shownThreads, actions: shownRecords)
        await reloadLists()

        let ids = proposals.map(\.id)
        do {
            let result =
                approving ? try await client.approve(actionIds: ids) : try await client.reject(actionIds: ids)
            let records = settle(records: ids, token: token, with: result.records)
            let threads = settle(proposals.map(\.threadId), token: token, with: result.threads)
            await save(threads: threads, actions: records)
        } catch {
            let restoredRecords = proposals.compactMap { pendingRecords.refused(token, for: $0.id) }
            let restoredThreads = proposals.compactMap { pendingThreads.refused(token, for: $0.threadId) }
            await save(threads: restoredThreads, actions: restoredRecords)
            if (error as? APIError)?.code == .conflict {
                problem = Problem(message: "The thread has changed since this was suggested, so it wasn't applied.")
                await refresh()
            } else {
                report(error)
            }
        }
        await reloadLists()
    }

    /// The server accepted the change with `token` for these threads and answered with `copies`. Returns what to
    /// show: each thread as the server has it, with any other pending change on top, and any copy that had
    /// nothing pending.
    func settle(_ threadIDs: [String], token: UUID, with copies: [MailThread]) -> [MailThread] {
        let byID = Dictionary(copies.map { ($0.id, $0) }, uniquingKeysWith: { $1 })
        var shown: [String: MailThread] = [:]
        for id in threadIDs {
            if let value = pendingThreads.accepted(token, for: id, copy: byID[id]) { shown[id] = value }
        }
        for copy in copies where shown[copy.id] == nil {
            shown[copy.id] = pendingThreads.serverSent(copy, for: copy.id)
        }
        return Array(shown.values)
    }

    func settle(records ids: [String], token: UUID, with copies: [ActionRecord]) -> [ActionRecord] {
        let byID = Dictionary(copies.map { ($0.id, $0) }, uniquingKeysWith: { $1 })
        var shown: [String: ActionRecord] = [:]
        for id in ids {
            if let value = pendingRecords.accepted(token, for: id, copy: byID[id]) { shown[id] = value }
        }
        for copy in copies where shown[copy.id] == nil {
            shown[copy.id] = pendingRecords.serverSent(copy, for: copy.id)
        }
        return Array(shown.values)
    }

    /// The other threads the copy's lists hold from the same senders in the same inboxes as `named`, for letting in
    /// and blocking, which the contract applies to all of them together; none for any other action.
    private func senderSiblings(of named: [String: MailThread], for action: ActionInput) -> [String] {
        guard action == .allowSender || action == .blockSender else { return [] }
        let senders = Set(named.values.compactMap(\.senderKey))
        guard !senders.isEmpty else { return [] }
        return lists.everyThread.filter { thread in
            named[thread.id] == nil && thread.senderKey.map(senders.contains) == true
        }.map(\.id)
    }
}

extension [String] {
    /// Each once, in its first place.
    var eachOnce: [String] {
        var seen = Set<String>()
        return filter { seen.insert($0).inserted }
    }
}
