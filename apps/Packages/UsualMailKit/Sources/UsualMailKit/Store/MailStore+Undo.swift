import Foundation

// Taking back what the person did: the undo strip's Undo, for the last action, and going back further, one step at a
// time and newest first, which is the Mac's Z.

/// One of the person's own actions that can still be taken back.
struct OwnAction {
    /// Its turn among everything the person asked for, mails sent among them (`MailStore.nextAsk`).
    let order: Int
    var recent: RecentAction
    /// Where the mails this device showed were, by thread, when it was all of a sender's mail. Any other action's are
    /// kept by record (`MailStore.undoSnapshots`).
    var before: [String: ThreadPlacement] = [:]
}

/// What came of taking an action back, for the strip's words.
public struct UndoneStep: Hashable, Sendable, Identifiable {
    public enum Outcome: Hashable, Sendable {
        case undone
        /// Something changed the same part of the mail since, or the mail is gone, so the server can't put it back.
        case tooLate
        /// The server couldn't be reached, or wouldn't.
        case failed
    }

    /// A new one each time, so the same mail taken back twice is said twice.
    public let id = UUID()
    public let outcome: Outcome
    /// The mails it is about, those this device has.
    public let threadIDs: [String]
    /// How many it is about.
    public let count: Int
    /// How many more were left as they are, since something changed them after the action.
    public let left: Int
    /// The mail's subject, when it is about one, or the sentence of the rule it was.
    public let subject: String?
    /// Who they are all from, when it was all of a sender's mail.
    public let sender: String?

    init(
        outcome: Outcome, threadIDs: [String], subject: String? = nil, count: Int? = nil, left: Int = 0,
        sender: String? = nil
    ) {
        self.outcome = outcome
        self.threadIDs = threadIDs
        self.count = count ?? threadIDs.count
        self.left = left
        self.subject = subject
        self.sender = sender
    }
}

/// What `MailStore.undoNewest()` did.
public enum UndoneNewest: Hashable, Sendable {
    /// An action: `MailStore.undoneStep` says how it went.
    case action
    /// A mail just sent, held until then: a draft again, for the composer.
    case mail(Draft)
    /// There was nothing to take back, or the mail just sent had gone.
    case nothing
}

extension MailStore {
    /// How many of the person's actions can be taken back one after another.
    static let undoDepth = 20

    /// The turn of what the person asks for now.
    func nextAsk() -> Int {
        asksMade += 1
        return asksMade
    }

    /// An action the person asked for is on its way to the server, until `askEnded()`.
    func askBegan() -> Int {
        asksOnTheirWay += 1
        return nextAsk()
    }

    func askEnded() {
        asksOnTheirWay -= 1
        guard asksOnTheirWay == 0 else { return }
        let waiting = askWaiters
        askWaiters = []
        waiting.forEach { $0.resume() }
    }

    /// The server did what the person asked for: the strip offers to undo it, and `undoNewest()` takes it back in its
    /// turn. Nil when it left nothing to undo.
    func remember(_ recent: RecentAction?, order: Int, before: [String: ThreadPlacement] = [:]) {
        lastAction = recent
        guard let recent else { return }
        keep(OwnAction(order: order, recent: recent, before: before))
        if ownActions.count > Self.undoDepth { ownActions.removeFirst() }
    }

    private func keep(_ own: OwnAction) {
        ownActions.insert(own, at: ownActions.firstIndex { $0.order > own.order } ?? ownActions.endIndex)
    }

    /// Undoes the person's last action, on every thread it touched. A record that is no longer applied (failed since,
    /// its write to the mailbox refused and the change taken back by the server; or undone on another device) is left
    /// out quietly: there is nothing to undo, and the server's conflict for it isn't the person's problem; the others
    /// are undone as usual (the narrow review and last check of 2026-12-05).
    public func undoLastAction() async {
        guard let recent = lastAction else { return }
        lastAction = nil
        let own = ownActions.first { $0.recent.id == recent.id }
        ownActions.removeAll { $0.recent.id == recent.id }
        let step = await takeBack(own ?? OwnAction(order: nextAsk(), recent: recent))
        // What went as asked shows in the lists; anything else has to be said.
        if let step, step.outcome != .undone { undoneStep = step }
    }

    /// Takes back the newest thing the person did here that still stands, then, asked again, the one before it: an
    /// action, or a mail just sent while the server holds it. What was asked for a moment ago and is still on its way
    /// is waited for, and so is an undo under way, so pressing twice takes back two, in order.
    public func undoNewest() async -> UndoneNewest {
        let before = goingBack
        let step = Task { [weak self] () -> UndoneNewest in
            _ = await before?.value
            return await self?.goBack() ?? .nothing
        }
        goingBack = step
        return await step.value
    }

    private func goBack() async -> UndoneNewest {
        while asksOnTheirWay > 0 {
            await withCheckedContinuation { askWaiters.append($0) }
        }
        if let mail = newestSent, mail.order > ownActions.last?.order ?? 0 {
            guard mail.isHeld(at: now), let draft = await takeBack(draftID: mail.id) else { return .nothing }
            return .mail(draft)
        }
        while let own = ownActions.popLast() {
            if lastAction?.id == own.recent.id { lastAction = nil }
            guard let step = await takeBack(own) else { continue }
            undoneStep = step
            return .action
        }
        return .nothing
    }

    /// The mail sent last from this device, while the strip shows it; not one that failed, which stays there until the
    /// person has seen it.
    private var newestSent: OutgoingMail? {
        outgoing.filter { if case .failed = $0.state { false } else { true } }.max { $0.order < $1.order }
    }

    /// Undoes an action on every thread where it still stands. Nil when it stands on none: taken back on another device,
    /// or by the mailbox's refusal. One the server couldn't be asked for stays to be tried again.
    private func takeBack(_ own: OwnAction) async -> UndoneStep? {
        if let sender = own.recent.sender { return await takeBack(own, allFrom: sender) }
        if let rule = own.recent.rule { return await takeBack(own, rule: rule) }
        let known = (try? await local.actions(ids: own.recent.records.map(\.id))) ?? [:]
        let standing = own.recent.records.filter { known[$0.id].map { $0.state == .applied } ?? true }
        let late = standing.filter { known[$0.id]?.undoable == false }
        var ended: [UndoneStep.Outcome: [String]] = late.isEmpty ? [:] : [.tooLate: late.map(\.threadId)]
        let can = standing.filter { known[$0.id]?.undoable != false }
        // What one request did, one request takes back.
        for batch in can.compactMap(\.batch).eachOnce {
            let records = can.filter { $0.batch == batch }
            let before = records.compactMap { record in undoSnapshots[record.id].map { (record.threadId, $0) } }
            let result = await undo(
                batch, of: own.recent.action, records: records, from: Dictionary(before, uniquingKeysWith: { $1 }))
            let threads = records.map(\.threadId)
            switch result {
            case .undone(let result):
                ended[.undone, default: []] += threads.filter { !result.left.contains($0) }
                ended[.tooLate, default: []] += threads.filter(result.left.contains)
            case .gone: ended[.tooLate, default: []] += threads
            case .failed: ended[.failed, default: []] += threads
            }
        }
        for record in can where record.batch == nil {
            ended[await undo(record), default: []].append(record.threadId)
        }
        if ended[.failed] != nil { keep(own) }
        for outcome in [UndoneStep.Outcome.failed, .undone, .tooLate] {
            guard let threads = ended[outcome], !threads.isEmpty else { continue }
            let subject = threads.count == 1 ? await currentThread(id: threads[0])?.subject : nil
            let left = outcome == .undone ? ended[.tooLate]?.count ?? 0 : 0
            return UndoneStep(outcome: outcome, threadIDs: threads, subject: subject, left: left)
        }
        return nil
    }

    private func takeBack(_ own: OwnAction, allFrom sender: RecentAction.WholeSender) async -> UndoneStep? {
        let outcome = await undo(sender.batch, of: own.recent.action, records: [], from: own.before)
        senderPages.recount(sender.key)
        guard case .undone(let result) = outcome else {
            if outcome == .failed { keep(own) }
            return UndoneStep(
                outcome: outcome == .failed ? .failed : .tooLate, threadIDs: Array(own.before.keys),
                count: sender.changed, sender: sender.name)
        }
        if result.undone == 0, result.left.isEmpty { return nil }
        let undone = result.undone > 0
        let left = Set(result.left)
        return UndoneStep(
            outcome: undone ? .undone : .tooLate, threadIDs: own.before.keys.filter { left.contains($0) != undone },
            count: undone ? result.undone : left.count, left: undone ? left.count : 0, sender: sender.name)
    }

    /// First the mail the rule sorted, then the rule. Tried again after a failure, it goes on where it stopped.
    private func takeBack(_ own: OwnAction, rule kept: RecentAction.KeptRule) async -> UndoneStep? {
        var own = own
        let failed = UndoneStep(outcome: .failed, threadIDs: [], subject: kept.rule.text)
        var left: [String] = []
        var changed = kept.changed
        if let batch = kept.batch {
            switch await undo(batch, of: own.recent.action, records: [], from: [:]) {
            case .undone(let result): left = result.left
            case .gone: changed = 0
            case .failed:
                keep(own)
                return failed
            }
            own.recent.rule?.batch = nil
        }
        do {
            try await putBack(kept)
        } catch let error as APIError where error.code == .notFound {
            return UndoneStep(outcome: .tooLate, threadIDs: [], subject: kept.rule.text)
        } catch {
            report(error)
            keep(own)
            return failed
        }
        return UndoneStep(
            outcome: .undone, threadIDs: [], subject: kept.rule.text, count: changed, left: left.count)
    }

    /// What the server says to taking back what one call did.
    private enum BatchAnswer: Equatable {
        case undone(UndoBatchResult)
        /// It knows nothing of that call any more, as after its inbox was disconnected: asking again brings nothing.
        case gone
        /// It couldn't be asked, or wouldn't.
        case failed
    }

    /// Takes back what one call did to several threads, with one request: the threads this device shows go back at once
    /// (`before`), and those the server left as they are come back as they were.
    private func undo(
        _ batch: String, of action: ActionInput, records: [ActionRecord], from before: [String: ThreadPlacement]
    ) async -> BatchAnswer {
        let token = UUID()
        await showUndone(records, of: action, from: before, token: token)
        do {
            let result = try await client.undo(batch: batch)
            let left = Set(result.left)
            // The server's copies come as events.
            let stayed = before.keys.filter(left.contains).compactMap { pendingThreads.refused(token, for: $0) }
            let threads = settle(before.keys.filter { !left.contains($0) }, token: token, with: [])
            let refused = records.filter { left.contains($0.threadId) }
                .compactMap { pendingRecords.refused(token, for: $0.id) }
            let undone = records.filter { !left.contains($0.threadId) }.map(\.id)
            await save(threads: stayed + threads, actions: refused + settle(records: undone, token: token, with: []))
            undone.forEach(forgetUndone)
            await reloadLists()
            return .undone(result)
        } catch {
            let threads = before.keys.compactMap { pendingThreads.refused(token, for: $0) }
            await save(threads: threads, actions: records.compactMap { pendingRecords.refused(token, for: $0.id) })
            let isGone = (error as? APIError)?.code == .notFound
            if !isGone { report(error) }
            await reloadLists()
            return isGone ? .gone : .failed
        }
    }

    /// What was kept for undoing this record has served: the thread is back where it was, and the sender it let in or
    /// blocked stands as before.
    func forgetUndone(_ recordID: String) {
        undoSnapshots[recordID] = nil
        restoreUnblocked(recordID)
        if let before = standingsBefore.removeValue(forKey: recordID) {
            senderPages.take([before.sender: before.standing])
        }
    }

    /// A record just undone, or refused by the mailbox, is nothing for the strip to offer any more. The rule that made
    /// one still is.
    func forgetFromLastAction(_ record: ActionRecord) {
        guard var recent = lastAction, recent.made(record) else { return }
        recent.records.removeAll { $0.id == record.id }
        recent.sender?.changed -= 1
        lastAction = recent.count > 0 ? recent : nil
    }
}
