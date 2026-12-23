import Foundation

extension MailStore {
    /// Whether mail can be written here: the inboxes say how they send (`Inbox.sending`), as a server's do since 0.4.0
    /// and the copy keeps, so it holds offline too. An older server sends plain text from one address and holds nothing
    /// back, so the apps offer no writing there.
    public var canWrite: Bool {
        lists.inboxes.contains { $0.sending != nil }
    }

    /// The most the files of one mail may weigh together, in bytes: as the server says, else what the smallest takes.
    public var maxFilesBytes: Int {
        serverInfo?.sending?.maxFilesBytes ?? 10_000_000
    }

    /// Saves a draft, new or changed, and keeps the server's copy. Returns it, or nil if the server refused (the
    /// problem says why).
    @discardableResult
    public func saveDraft(_ input: DraftInput) async -> Draft? {
        do {
            let draft = try await client.saveDraft(input)
            await keep(draft)
            return draft
        } catch {
            report(error)
            return nil
        }
    }

    /// Sends a saved draft as `input` says, now without one, and follows it (`outgoing`). Returns the draft as the
    /// server answers: `queued` while it is held, `sent` (with a `note` when the provider added one), `sending`, or
    /// `failed` with its `error`. A refused send is not an error: the draft comes back failed and stays, with the
    /// reason, in its thread and among the drafts. Nil means the server couldn't be asked, or didn't take it: a paused
    /// inbox sends nothing (`conflict`), which the problem says in words.
    @discardableResult
    public func send(draftID: String, _ input: SendInput? = nil) async -> Draft? {
        do {
            return try await sendDraft(draftID, input)
        } catch {
            let inboxId = try? await local.draft(id: draftID)?.inboxId
            report(error, inboxId: inboxId, ifPaused: .sending)
            return nil
        }
    }

    /// `send`, throwing what the server says.
    func sendDraft(_ id: String, _ input: SendInput?) async throws -> Draft {
        let draft = try await client.sendDraft(id: id, input)
        await keep(draft)
        track(draft, holdSeconds: input?.undoSeconds)
        return draft
    }

    /// Takes back a mail that waits to go out: it is a draft again, which this returns. Nil when it can't be, which the
    /// problem says in words: it went out meanwhile, or the server can't be reached.
    @discardableResult
    public func takeBack(draftID: String) async -> Draft? {
        do {
            let draft = try await client.unsendDraft(id: draftID)
            await keep(draft)
            forgetOutgoing(draftID)
            return draft
        } catch let error as APIError where error.code == .conflict || error.code == .notFound {
            problem = Problem(message: Self.tooLateToTakeBack)
            startRefresh()
        } catch {
            report(error)
        }
        return nil
    }

    /// Undo pressed as the mail went out.
    static let tooLateToTakeBack = "It had already gone out, so it couldn't be taken back."

    /// Deletes a draft; a planned one doesn't go out then. Returns false if the server refused.
    @discardableResult
    public func deleteDraft(_ draft: Draft) async -> Bool {
        do {
            try await removeDraft(id: draft.id)
            return true
        } catch {
            report(error)
            return false
        }
    }

    /// `deleteDraft`, throwing what the server says. One already gone there is no error.
    func removeDraft(id: String) async throws {
        do {
            try await client.deleteDraft(id: id)
        } catch let error as APIError where error.code == .notFound {
            // Already gone on the server.
        }
        forgetOutgoing(id)
        await write(RefreshKeep(drafts: [id])) { try $0.deleteDraft(id: id) }
        await reloadLists()
    }

    /// People to write to whose name or address starts with `text`: the server's, those written to first; from the mail
    /// on this device when it can't be asked.
    func people(matching text: String, inboxId: String?) async -> [Person] {
        if let found = try? await client.people(matching: text, inboxId: inboxId) { return found }
        let own = Set(lists.inboxes.flatMap(\.sendAddresses).map(\.email))
        return Self.people(matching: text, in: lists.everyThread, own: own)
    }

    /// The people of these threads who are let in and match, the newest first, each once.
    static func people(matching text: String, in threads: [MailThread], own: Set<String>) -> [Person] {
        let typed = text.lowercased()
        var seen = own
        var found: [Person] = []
        for thread in threads.sorted(by: { $0.lastMessageAt > $1.lastMessageAt }) where !thread.screened {
            for person in thread.participants {
                let words = (person.name ?? "").lowercased().split { !$0.isLetter && !$0.isNumber }
                let matches =
                    person.email.lowercased().hasPrefix(typed) || words.contains { $0.hasPrefix(typed) }
                    || (person.name ?? "").lowercased().hasPrefix(typed)
                guard matches, seen.insert(person.email.lowercased()).inserted else { continue }
                found.append(Person(email: person.email, name: person.name, lastAt: thread.lastMessageAt))
            }
        }
        return Array(found.prefix(8))
    }

    /// Keeps the server's copy of a draft. A sent draft without a note goes at once, as the server doesn't keep it; one
    /// with a note stays in its thread for a day.
    func keep(_ draft: Draft) async {
        await write(RefreshKeep(drafts: [draft.id])) { try $0.upsert(drafts: [draft]) }
        await reloadLists()
    }
}
