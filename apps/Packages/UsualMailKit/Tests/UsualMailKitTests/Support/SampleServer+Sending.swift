import Foundation

@testable import UsualMailKit

/// The stand-in server's writing and sending (docs/contract-sending.md): drafts with their address, files and forwarded
/// mail, looked up one by one; a save over the version it names and no other; a send held as `queued` (`undoSeconds`,
/// `at`) until a test lets it go (`letGo`), taken back or deleted; a queued draft refuses changes, and one that was sent
/// is gone and remembered; files put on and taken off; the people a test gives it (`State.people`); and the answers its
/// AI writes (`State.draftAnswers`). Its translations are here too (`State.translations`).
extension SampleServer {
    /// The drafts' and people's routes, or nil for any other.
    func sendingReply(method: String, parts: [String], query: [String: String], request: URLRequest) throws
        -> StubReply?
    {
        let body = request.httpBody ?? Data()
        guard parts.first == "v1", parts.count >= 2 else { return nil }
        switch (method, parts[1], parts.count) {
        case ("GET", "people", 2):
            let typed = (query["q"] ?? "").lowercased()
            let people = state.withLock { $0.people }
            return .json(people.filter { $0.email.hasPrefix(typed) || ($0.name ?? "").lowercased().contains(typed) })
        case ("GET", "drafts", 2):
            return .json(Page(items: data.drafts.filter { [.draft, .queued, .failed].contains($0.state) }))
        case ("POST", "drafts", 2):
            return save(try MailJSON.decoder().decode(DraftInput.self, from: body))
        case ("POST", "drafts", 3) where parts[2] == "ask":
            let input = try MailJSON.decoder().decode(DraftAskInput.self, from: body)
            return state.withLock { state in
                state.draftAsks.append(input)
                let plain = DraftAskResult(text: "Answer \(state.draftAsks.count)", sentRead: 2)
                let answer = state.draftAnswers.isEmpty ? plain : state.draftAnswers.removeFirst()
                state.drafted[input.threadId] = answer.text
                return .json(answer)
            }
        case ("POST", "messages", 4) where parts[3] == "translate":
            let input = try MailJSON.decoder().decode(TranslateInput.self, from: body)
            return state.withLock { state in
                state.translateAsks[parts[2], default: []].append(input.language)
                return state.translations[parts[2]].map { .json($0) } ?? Self.missing(parts[2], in: state)
            }
        case ("GET", "drafts", 3):
            return draft(parts[2]).map { .json($0) } ?? missing(parts[2])
        case ("DELETE", "drafts", 3):
            guard draft(parts[2]) != nil else { return missing(parts[2]) }
            state.withLock { $0.data.drafts.removeAll { $0.id == parts[2] } }
            return .noContent
        case ("POST", "drafts", 4) where parts[3] == "send":
            return send(
                parts[2], body.isEmpty ? SendInput() : try MailJSON.decoder().decode(SendInput.self, from: body))
        case ("POST", "drafts", 4) where parts[3] == "unsend":
            return unsend(parts[2])
        case ("POST", "drafts", 4) where parts[3] == "files":
            let type = request.value(forHTTPHeaderField: "Content-Type") ?? ""
            return addFile(to: parts[2], name: query["name"] ?? "", type: type, bytes: body)
        case ("DELETE", "drafts", 5) where parts[3] == "files":
            return change(parts[2]) { draft in draft.files?.removeAll { $0.id == parts[4] } }
        case ("GET", "drafts", 5) where parts[3] == "files":
            guard let bytes = state.withLock({ $0.uploads[parts[4]] }) else { return missing(parts[2]) }
            return StubReply(status: 200, body: bytes, headers: ["Content-Type": "application/pdf"])
        default: return nil
        }
    }

    /// Sends what a draft was held for, as the server's timer would, and returns the copy its event carries.
    func letGo(_ id: String) -> Draft {
        state.withLock { state in Self.go(id, in: &state) }
    }

    func draft(_ id: String) -> Draft? { data.drafts.first { $0.id == id } }

    /// Changes a draft as somebody else would, and returns the copy its event carries.
    func changeDraft(_ id: String, by doer: Doer, _ change: (inout Draft) -> Void) -> Draft {
        state.withLock { state in
            let index = state.data.drafts.firstIndex { $0.id == id }!
            change(&state.data.drafts[index])
            state.data.drafts[index].createdBy = doer
            state.data.drafts[index].version += 1
            return state.data.drafts[index]
        }
    }

    /// The answer the AI wrote last for a thread.
    func drafted(_ thread: String) -> String? { state.withLock { $0.drafted[thread] } }

    private static let waiting = StubReply.error(
        "conflict", "This mail is waiting to be sent. Take it back before changing it", status: 409)

    /// What is said of a draft that isn't there.
    private func missing(_ id: String) -> StubReply { state.withLock { Self.missing(id, in: $0) } }

    private static func missing(_ id: String?, in state: State) -> StubReply {
        id.map(state.sentDrafts.contains) == true
            ? .error("conflict", "This mail has been sent", status: 409)
            : .error("not_found", "No such draft", status: 404)
    }

    private func save(_ input: DraftInput) -> StubReply {
        state.withLock { state in
            let existing = state.data.drafts.first { $0.id == input.id }
            if input.id != nil, existing == nil { return Self.missing(input.id, in: state) }
            if existing?.state == .queued { return Self.waiting }
            if let existing, let version = input.version, version != existing.version {
                return .error("conflict", "This draft was changed since you saw it", status: 409)
            }
            if existing == nil { state.nextID += 1 }
            let forwardOf = input.forwardOf ?? existing?.forwardOf
            let original = state.data.messages.first { $0.id == forwardOf }
            let inbox = state.data.inboxes.first { $0.id == input.inboxId }
            let answered = state.data.messages.first { $0.id == input.inReplyToMessageId }
            let from = answered.flatMap { inbox?.replyAddress(to: $0).email } ?? inbox?.sendAddresses.first?.email
            let draft = Draft(
                id: existing?.id ?? "drf_\(state.nextID)", inboxId: input.inboxId, threadId: input.threadId,
                inReplyToMessageId: input.inReplyToMessageId, from: input.from ?? existing?.from ?? from, to: input.to,
                cc: input.cc ?? [], bcc: input.bcc ?? [], subject: input.subject, body: input.body,
                quote: input.quote ?? existing?.quote, forwardOf: forwardOf,
                files: existing?.files
                    ?? (original?.attachments ?? []).filter { !$0.inline }.map {
                        DraftFile(
                            id: $0.id, filename: $0.filename, mimeType: $0.mimeType, size: $0.size, forwarded: true)
                    },
                createdBy: .person(deviceId: "dev_test"), state: .draft,
                updatedAt: state.data.now, version: (existing?.version ?? 0) + 1)
            state.data.drafts.removeAll { $0.id == draft.id }
            state.data.drafts.append(draft)
            return .json(draft)
        }
    }

    private func send(_ id: String, _ input: SendInput) -> StubReply {
        if paused(draft(id)?.inboxId) {
            return .error("conflict", "This inbox is paused, so it can't send mail. Resume it first.", status: 409)
        }
        return state.withLock { state in
            guard let index = state.data.drafts.firstIndex(where: { $0.id == id }) else {
                return Self.missing(id, in: state)
            }
            guard state.data.drafts[index].state != .queued else {
                return .error("conflict", "This mail is already waiting to be sent", status: 409)
            }
            if let seen = input.version, seen != state.data.drafts[index].version {
                return .error("conflict", "This draft was changed since you saw it, so it wasn't sent.", status: 409)
            }
            let now = state.data.now
            guard let sendAt = input.at ?? input.undoSeconds.map({ now.addingTimeInterval(TimeInterval($0)) }),
                sendAt > now
            else { return .json(Self.go(id, in: &state)) }
            state.data.drafts[index].state = .queued
            state.data.drafts[index].sendAt = sendAt
            state.data.drafts[index].error = nil
            state.data.drafts[index].version += 1
            return .json(state.data.drafts[index])
        }
    }

    private static func go(_ id: String, in state: inout State) -> Draft {
        let index = state.data.drafts.firstIndex { $0.id == id }!
        state.data.drafts[index].sendAt = nil
        if let refusal = state.sendRefusal {
            state.data.drafts[index].state = .failed
            state.data.drafts[index].error = refusal
        } else {
            state.data.drafts[index].state = .sent
            state.data.drafts[index].error = nil
            state.data.drafts[index].note = state.sendNote
        }
        state.data.drafts[index].version += 2  // sending, then sent or failed, in one answer
        let draft = state.data.drafts[index]
        // A sent draft without a note isn't kept.
        if !draft.isKept {
            state.data.drafts.remove(at: index)
            state.sentDrafts.insert(id)
        }
        return draft
    }

    private func unsend(_ id: String) -> StubReply {
        guard let draft = draft(id) else { return missing(id) }
        guard draft.state == .queued else {
            return .error("conflict", "This mail has been sent, so it can't be taken back", status: 409)
        }
        return change(id) { draft in
            draft.state = .draft
            draft.sendAt = nil
        }
    }

    private func addFile(to id: String, name: String, type: String, bytes: Data) -> StubReply {
        let file = state.withLock { state in
            state.nextID += 1
            let file = DraftFile(id: "dfl_\(state.nextID)", filename: name, mimeType: type, size: bytes.count)
            state.uploads[file.id] = bytes
            return file
        }
        return change(id) { $0.files = ($0.files ?? []) + [file] }
    }

    private func change(_ id: String, _ change: (inout Draft) -> Void) -> StubReply {
        state.withLock { state in
            guard let index = state.data.drafts.firstIndex(where: { $0.id == id }) else {
                return Self.missing(id, in: state)
            }
            change(&state.data.drafts[index])
            state.data.drafts[index].version += 1
            return .json(state.data.drafts[index])
        }
    }
}

extension SampleServer {
    /// How `inbox` sends after `change`, as the contract says: a name nobody chose goes back to the mailbox's, and the
    /// added addresses replace those added before.
    static func sending(_ change: InboxSendingPatch, for inbox: Inbox) -> InboxSending {
        var sending = inbox.sending ?? InboxSending(addresses: inbox.sendAddresses)
        if let name = change.name {
            sending.name = name
            sending.addresses[0].name = name ?? inbox.name
        }
        sending.signature = change.signature ?? sending.signature
        if let aliases = change.aliases {
            sending.addresses.removeAll { $0.source == .person }
            sending.addresses += aliases.map {
                SendAddress(email: $0.email, name: $0.name ?? sending.addresses[0].name, source: .person)
            }
        }
        return sending
    }
}
