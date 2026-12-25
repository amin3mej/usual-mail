import Foundation

/// Events that change the copy alike, so that a run of them is one write and one reading of the lists: what changed in
/// threads, what was done to them, and the numbers that follow.
private struct EventRun {
    var threads: [MailThread] = []
    var records: [ActionRecord] = []
    var counts: Counts?
    var triage: [String: Int] = [:]
    var isEmpty = true

    /// Whether `event` belongs in the run.
    mutating func takes(_ event: MailEvent) -> Bool {
        switch event {
        case .threadChanged(let thread): threads.append(thread)
        case .actionRecorded(let record): records.append(record)
        case .countsChanged(let counts): self.counts = PendingChanges.newer(self.counts, counts)
        case .triagePending(let inboxId, let count): triage[inboxId] = count
        default: return false
        }
        isEmpty = false
        return true
    }
}

extension MailStore {
    /// Applies a server event at once. A copy older than the stored one is ignored, so events and a refresh may
    /// arrive in any order.
    public func receive(_ event: MailEvent) async {
        await receive([event])
    }

    /// Applies events in order, those of a run together (`EventRun`): what one action on thousands of mails brings
    /// shows as one change.
    func receive(_ events: [MailEvent]) async {
        var run = EventRun()
        for event in events where !run.takes(event) {
            await apply(run)
            run = EventRun()
            await applyAlone(event)
        }
        await apply(run)
    }

    private func apply(_ run: EventRun) async {
        guard !run.isEmpty else { return }
        // A newer copy of the open thread: its messages, and their sender pictures, come only with its detail.
        var refetch: String?
        if let open = openThreadID, let newest = run.threads.filter({ $0.id == open }).map(\.version).max() {
            let stored = try? await local.thread(id: open)
            if newest > (stored?.version ?? 0) { refetch = open }
        }
        let refused = await newlyRefused(run.records)
        let threads = run.threads.map { pendingThreads.serverSent($0, for: $0.id) }
        let records = run.records.map { pendingRecords.serverSent($0, for: $0.id) }
        let counts = run.counts
        let ids = RefreshKeep(threads: Set(threads.map(\.id)), records: Set(records.map(\.id)))
        await write(ids) { writer in
            try writer.upsert(threads: threads)
            try writer.upsert(actions: records)
            if let counts { try writer.save(counts: counts) }
        }
        triagePending.merge(run.triage) { $1 }
        if let refetch { Task { await self.reloadOpenThread(refetch) } }
        await fetchThreads(behind: run.records)
        tellRefused(refused)
        senderPages.changed(run.threads)
        await reloadLists()
    }

    /// Handled shows a record with its thread: fetches those this device hasn't seen. What a person did isn't in
    /// Handled unless it needs a look, and there may be thousands of it.
    private func fetchThreads(behind records: [ActionRecord]) async {
        let shown = records.filter { $0.actor.kind != "person" || $0.needsALook }.map(\.threadId).eachOnce
        guard !shown.isEmpty, let held = try? await local.threads(ids: shown) else { return }
        for id in shown where held[id] == nil { Task { await self.fetchThread(id) } }
    }

    /// The records that failed only now: one that had may still change, as when it gets a note.
    private func newlyRefused(_ records: [ActionRecord]) async -> [ActionRecord] {
        let failed = Dictionary(records.filter { $0.state == .failed }.map { ($0.id, $0) }, uniquingKeysWith: { $1 })
        guard !failed.isEmpty else { return [] }
        let known = (try? await local.actions(ids: Array(failed.keys))) ?? [:]
        return failed.values.filter { known[$0.id]?.state != .failed }
    }

    /// Of the person's own actions, those the mailbox refused after the server had taken them: the server put the mails
    /// back, and the strip says so, beside Undo for the rest of the action. One action's refusals add up as they come.
    private func tellRefused(_ records: [ActionRecord]) {
        for record in records {
            guard let own = ownActions.last(where: { $0.recent.made(record) }) else { continue }
            var refused =
                refusedAsk.flatMap { $0.id == own.order ? $0 : nil }
                ?? RefusedAsk(
                    id: own.order, action: own.recent.action, count: 0, reason: .mailbox(record.error),
                    sender: own.recent.sender?.name, byRule: own.recent.rule != nil)
            refused.count += 1
            refusedAsk = refused
            forgetFromLastAction(record)
        }
    }

    private func applyAlone(_ event: MailEvent) async {
        switch event {
        case .inboxChanged(let inbox):
            await write(RefreshKeep(inboxes: [inbox.id])) { try $0.upsert(inboxes: [inbox]) }
        case .inboxRemoved(let inboxId):
            await write(RefreshKeep(inboxes: [inboxId])) { try $0.deleteInbox(id: inboxId) }
            triagePending[inboxId] = nil
        case .threadRemoved(let threadId, _):
            pendingThreads.forget(threadId)
            // Its records leave Handled with it (docs/contract.md, "Lists").
            await write(RefreshKeep(threads: [threadId])) { try $0.removeThread(id: threadId) }
            if openThreadID == threadId { await open(threadID: nil) }
        case .draftChanged(let draft):
            // A sent draft without a note goes at once: the server doesn't keep it, and `draft.removed` follows.
            follow(draft, before: try? await local.draft(id: draft.id))
            await write(RefreshKeep(drafts: [draft.id])) { try $0.upsert(drafts: [draft]) }
            composers.all.forEach { $0.follow(draft) }
        case .draftRemoved(let draftId, _):
            // A sent draft's note at the end of its day, or a draft deleted or sent elsewhere.
            followRemoval(of: draftId)
            await write(RefreshKeep(drafts: [draftId])) { try $0.deleteDraft(id: draftId) }
        case .ruleChanged(let rule):
            await write(RefreshKeep(rules: [rule.id])) { try $0.upsert(rules: [rule]) }
        case .ruleRemoved(let ruleId, _):
            await write(RefreshKeep(rules: [ruleId])) { try $0.deleteRule(id: ruleId) }
        case .aiStatusChanged(let status):
            await write(RefreshKeep()) { try $0.save(aiStatus: status) }
        case .aiSettingsChanged(let settings):
            await write(RefreshKeep()) { try $0.save(aiSettings: settings) }
        case .briefReady(let briefId):
            Task { await self.fetchBrief(briefId) }
        case .senderChanged(let change):
            apply(change)
            senderPages.changed(change)
            return
        case .unsubscribeChanged(let unsubscribe):
            apply(unsubscribe)
            return
        case .codeChanged(let code, let link, let now):
            codeEvents += 1
            show(code, link: link, serverNow: now)
            return
        case .alertRaised(let alert):
            take(alert)
            return
        case .alertSenderChanged(let change):
            alertSenderEvents += 1
            apply(change)
            return
        case .unknown, .threadChanged, .actionRecorded, .countsChanged, .triagePending:
            break
        }
        await reloadLists()
    }

    /// Fetches and stores a thread the copy doesn't have.
    func fetchThread(_ id: String) async {
        do {
            let detail = try await client.thread(id: id)
            let thread = pendingThreads.serverSent(detail.thread, for: id)
            await write(RefreshKeep(threads: [id])) { try $0.upsert(threads: [thread]) }
            await reloadLists()
        } catch {
            report(error, quietlyIfOffline: true)
        }
    }

    /// Fetches and stores a new brief.
    func fetchBrief(_ id: String) async {
        do {
            let brief = try await client.brief(id: id)
            await write(RefreshKeep(brief: true)) { try $0.save(brief: brief) }
            await reloadLists()
        } catch {
            report(error, quietlyIfOffline: true)
        }
    }
}
