import Foundation

extension APIClient {
    /// `GET /v1/papers`: one page of an inbox's receipts and invoices dated in `time` (docs/contract-papers.md). A
    /// person's: an agent's token is answered `needs_person`.
    public func papers(inboxId: String, in time: Range<Date>, cursor: String? = nil, limit: Int? = nil) async throws
        -> PapersPage
    {
        let span = [
            ("after", MailJSON.formatTime(time.lowerBound)), ("before", MailJSON.formatTime(time.upperBound)),
        ]
        let page = Self.listQuery(ListQuery(inboxId: inboxId, cursor: cursor, limit: limit))
        return try await send(request(.get, "/v1/papers", query: span + page))
    }
}
