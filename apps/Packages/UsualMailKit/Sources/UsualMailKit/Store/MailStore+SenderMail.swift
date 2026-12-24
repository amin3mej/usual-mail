import Foundation

/// A sender's mail as a whole (docs/contract-senders.md): their page, and one action for all of it.
extension MailStore {
    /// Whether there is a page for a sender: not on a server before 0.4.0.
    public var hasSenderMail: Bool { isSample || serverInfo?.senderMail == true }

    /// A sender's page, which follows their mail while something holds it. `load()` fills it.
    public func senderPage(_ sender: SenderKey) -> SenderPage {
        let page = SenderPage(sender, store: self)
        senderPages.add(page)
        return page
    }

    /// Does `action` to all of a sender's mail, as one step of undo. It shows at once on what this device has of it;
    /// the server does the rest, thousands if need be, and its events bring the copies. `mail` says who they are and
    /// how much there is, for the words. Returns whether the server took it.
    @discardableResult
    func act(_ action: SenderAction, onAllFrom mail: SenderMail) async -> Bool {
        let key = mail.key
        let name = mail.name ?? mail.address
        let held = await held(from: key).filter(action.changes)
        guard !isSample else {
            return await act(action.action, on: held.map(\.id), reason: nil, asked: true)
        }
        let order = askBegan()
        defer { askEnded() }
        let token = UUID()
        let before = Dictionary(held.map { ($0.id, $0.placement) }, uniquingKeysWith: { $1 })
        await save(threads: held.compactMap { show(action.action, on: $0, token: token) })
        await reloadLists()
        do {
            let result = try await client.act(action, onAllFrom: key)
            await save(threads: settle(Array(before.keys), token: token, with: []))
            let sender = result.batch.map {
                RecentAction.WholeSender(key: key, name: name, batch: $0, changed: result.changed)
            }
            remember(
                sender.map { RecentAction(action: action.action, records: [], sender: $0) }, order: order,
                before: before)
            await reloadLists()
            for page in senderPages.pages(of: key) { page.take(result.sender) }
            return true
        } catch {
            await save(threads: before.keys.compactMap { pendingThreads.refused(token, for: $0) })
            let count =
                switch action {
                case .done: mail.open
                case .read: mail.unread
                case .trash: mail.threads
                }
            report(error, of: action.action, count: count, order: order, asked: true, sender: name)
            await reloadLists()
            // It may have done some of it, or all, before the answer was lost.
            senderPages.recount(key)
            return false
        }
    }

    /// Lets a sender in, or blocks them, by address, so it works with none of their mail left too. It shows at once on
    /// what this device has of it, and can be undone when the server could record it. Returns whether the server took
    /// it.
    @discardableResult
    func decide(_ action: ActionInput, about mail: SenderMail) async -> Bool {
        let key = mail.key
        let held = await held(from: key)
        if isSample { return await act(action, on: held.prefix(1).map(\.id), reason: nil, asked: true) }
        let order = askBegan()
        defer { askEnded() }
        let token = UUID()
        let ids = held.map(\.id)
        let standings = senderPages.decide(action, about: [key])
        await save(threads: held.compactMap { show(action, on: $0, token: token) })
        await reloadLists()
        do {
            let result =
                action == .blockSender
                ? try await client.blockSender(key)
                : try await client.allowSender(inboxId: key.inboxId, address: key.address)
            let records = result.records.map { pendingRecords.serverSent($0, for: $0.id) }
            for record in records {
                undoSnapshots[record.id] = held.first { $0.id == record.threadId }?.placement
                standingsBefore[record.id] = standings[key].map { (key, $0) }
            }
            await save(threads: settle(ids, token: token, with: result.threads), actions: records)
            let undoable = records.filter { $0.state == .applied && $0.undoable }
            let words = action == .allowSender && mail.standing == .blocked ? Self.unblockedWords : nil
            remember(
                undoable.isEmpty ? nil : RecentAction(action: action, records: undoable, words: words), order: order)
            await reloadLists()
            return true
        } catch {
            await save(threads: ids.compactMap { pendingThreads.refused(token, for: $0) })
            senderPages.take(standings)
            report(error, of: action, count: 1, order: order, asked: true, sender: mail.name ?? mail.address)
            await reloadLists()
            return false
        }
    }

    /// What this device has of a sender's mail, trashed mail left out, the newest first.
    private func held(from sender: SenderKey) async -> [MailThread] {
        let listed = lists.everyThread.filter { $0.senderKey == sender }.map(\.id)
        let ids = listed + senderPages.pages(of: sender).flatMap { $0.threads.map(\.id) }
        return await currentThreads(ids: ids.eachOnce).values.filter { !$0.trashed }
            .sorted { ($0.lastMessageAt, $0.id) > ($1.lastMessageAt, $1.id) }
    }

    /// How a sender of the sample stands, which has no server to say it.
    func standing(of mail: SenderMail, in threads: [MailThread]) -> SenderMail {
        var mail = mail
        if blockedSenders?.contains(mail.key) == true {
            mail.standing = .blocked
        } else if !threads.isEmpty, threads.allSatisfy(\.screened) {
            mail.standing = .new
        }
        return mail
    }
}
