import Foundation

/// Writing and sending mail (docs/contract-sending.md): drafts, sending them, their files, and whom to write to.
extension APIClient {
    /// Drafts not sent yet, planned ones and failed sends, newest first.
    public func listDrafts(_ query: ListQuery = ListQuery()) async throws -> Page<Draft> {
        try await send(request(.get, "/v1/drafts", query: Self.listQuery(query)))
    }

    /// One draft as it is now. `conflict` for one that was sent and is gone, `not_found` for one that was deleted. Person
    /// only.
    public func draft(id: String) async throws -> Draft {
        try await send(request(.get, "/v1/drafts/\(Self.segment(id))"))
    }

    /// Saves a new draft, or changes one (`id`). `conflict` for one that is queued (take it back first) or was sent, and
    /// for one that isn't at `version` any more.
    public func saveDraft(_ input: DraftInput) async throws -> Draft {
        try await send(request(.post, "/v1/drafts", body: input))
    }

    /// An answer written by the server's AI (docs/contract-drafting.md): nothing is saved or sent. Person only. At most
    /// 20 a minute per device (`rate_limited` beyond); the server answers within about 45 seconds.
    public func askDraft(_ input: DraftAskInput) async throws -> DraftAskResult {
        try await send(request(.post, "/v1/drafts/ask", body: input))
    }

    /// Deletes a draft; a queued one doesn't go out then.
    public func deleteDraft(id: String) async throws {
        try await sendWithoutReply(request(.delete, "/v1/drafts/\(Self.segment(id))"))
    }

    /// Sends a draft: now without `input`, else as it says (`SendInput`), held by the server as `queued` until then.
    /// Person only.
    public func sendDraft(id: String, _ input: SendInput? = nil) async throws -> Draft {
        try await send(request(.post, "/v1/drafts/\(Self.segment(id))/send", body: input))
    }

    /// Takes a queued draft back: it is a `draft` again. `conflict` once it is on its way or sent, `not_found` for one that
    /// was deleted. Person only.
    public func unsendDraft(id: String) async throws -> Draft {
        try await send(request(.post, "/v1/drafts/\(Self.segment(id))/unsend"))
    }

    // MARK: Files

    /// Adds a file to a draft and returns the draft. `invalid`, in words, when the draft would weigh more than the
    /// server takes (`SendingInfo.maxFilesBytes`); check the size first, as a server may close the connection on a file
    /// that is too large before it can say so.
    public func addDraftFile(draftId: String, filename: String, mimeType: String, data: Data) async throws -> Draft {
        var upload = try request(
            .post, "/v1/drafts/\(Self.segment(draftId))/files", query: [("name", filename)])
        upload.httpBody = data
        upload.setValue(mimeType, forHTTPHeaderField: "Content-Type")
        // Counted while nothing moves, so a slow connection has time for a large file.
        upload.timeoutInterval = 120
        return try await send(upload)
    }

    /// Takes a file off a draft, a forwarded mail's too, and returns the draft.
    public func removeDraftFile(draftId: String, fileId: String) async throws -> Draft {
        try await send(
            request(.delete, "/v1/drafts/\(Self.segment(draftId))/files/\(Self.segment(fileId))"))
    }

    /// The bytes of a file on a draft.
    public func draftFile(draftId: String, fileId: String) async throws -> AttachmentData {
        let path = "/v1/drafts/\(Self.segment(draftId))/files/\(Self.segment(fileId))"
        let (data, response) = try await perform(request(.get, path, accept: "*/*"))
        return AttachmentData(data: data, mimeType: response.value(forHTTPHeaderField: "Content-Type"))
    }

    // MARK: Whom to write to

    /// People from the mail the server holds whose name or address starts with `text`, those written to first; without
    /// any text, the ones written to last. With an inbox, its people come before the others'. Person only.
    public func people(matching text: String = "", inboxId: String? = nil, limit: Int? = nil) async throws -> [Person] {
        var query: [(String, String)] = []
        if !text.isEmpty { query.append(("q", text)) }
        if let inboxId { query.append(("inboxId", inboxId)) }
        if let limit { query.append(("limit", String(limit))) }
        return try await send(request(.get, "/v1/people", query: query))
    }
}
