import Foundation

// Taking back what the person did: the undo strip's Undo, for the last action, and going back further, one step at a
// time and newest first, which is the Mac's Z.

/// One of the person's own actions that can still be taken back.
struct OwnAction {
    /// Its turn among everything the person asked for, mails sent among them (`MailStore.nextAsk`).
    let order: Int
    let recent: RecentAction

    var recordIDs: [String] { recent.records.map(\.id) }
}

/// What came of taking an action back, for the strip's words.
public struct UndoneStep: Hashable, Sendable, Identifiable {
    public enum Outcome: Hashable, Sendable {
        case undone
        /// Something changed the same part of the mail since, so the server can't put it back.
        case tooLate
        /// The server couldn't be reached, or wouldn't.
        case failed
    }

    /// A new one each time, so the same mail taken back twice is said twice.
    public let id = UUID()
    public let outcome: Outcome
    /// The mails it is about.
    public let threadIDs: [String]
    /// The mail's subject, when it is about one.
    public let subject: String?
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
    func remember(_ recent: RecentAction?, order: Int) {
        lastAction = recent
        guard let recent else { return }
        let place = ownActions.firstIndex { $0.order > order } ?? ownActions.endIndex
        ownActions.insert(OwnAction(order: order, recent: recent), at: place)
        if ownActions.count > Self.undoDepth { ownActions.removeFirst() }
    }

    /// Undoes the person's last action, on every thread it touched. A record that is no longer applied (failed since,
    /// its write to the mailbox refused and the change taken back by the server; or undone on another device) is left
    /// out quietly: there is nothing to undo, and the server's conflict for it isn't the person's problem; the others
    /// are undone as usual (the narrow review and last check of 2026-12-05).
    public func undoLastAction() async {
        guard let recent = lastAction else { return }
        lastAction = nil
        let ids = recent.records.map(\.id)
        let own = ownActions.first { $0.recordIDs == ids }
        ownActions.removeAll { $0.recordIDs == ids }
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
            if lastAction?.records.map(\.id) == own.recordIDs { lastAction = nil }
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
        var ended: [UndoneStep.Outcome: [ActionRecord]] = [:]
        for record in own.recent.records {
            let known = (try? await local.action(id: record.id)) ?? nil
            if let known, known.state != .applied { continue }
            let outcome = known?.undoable == false ? .tooLate : await undo(record)
            ended[outcome, default: []].append(record)
        }
        if ended[.failed] != nil {
            ownActions.insert(own, at: ownActions.firstIndex { $0.order > own.order } ?? ownActions.endIndex)
        }
        for outcome in [UndoneStep.Outcome.failed, .undone, .tooLate] {
            guard let records = ended[outcome] else { continue }
            let subject = records.count == 1 ? await currentThread(id: records[0].threadId)?.subject : nil
            return UndoneStep(outcome: outcome, threadIDs: records.map(\.threadId), subject: subject)
        }
        return nil
    }

    /// A record just undone is nothing for the strip to offer any more.
    func forgetFromLastAction(_ recordID: String) {
        guard var recent = lastAction else { return }
        recent.records.removeAll { $0.id == recordID }
        lastAction = recent.records.isEmpty ? nil : recent
    }
}
