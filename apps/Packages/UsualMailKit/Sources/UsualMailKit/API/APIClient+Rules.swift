import Foundation

// A rule and the mail an inbox already holds (docs/contract-rules.md): `ruleMatches` and `applyRule` in
// `core/src/api.ts`. Both are a person's: an agent's token is answered `needs_person`. Listing, making, changing and
// deleting rules is in APIClient+Routes.swift.

extension APIClient {
    /// `GET /v1/inboxes/:id/rules/matches`: how much of the inbox's mail a rule with this match would be for.
    public func ruleMatches(inboxId: String, match: RuleMatch) async throws -> RuleMatches {
        let fields = [
            ("from", match.from), ("domain", match.domain), ("listId", match.listId),
            ("subjectContains", match.subjectContains), ("to", match.to),
            ("automated", match.automated.map { $0 ? "true" : "false" }),
        ]
        let query = fields.compactMap { name, value in value.map { (name, $0) } }
        return try await send(request(.get, "/v1/inboxes/\(Self.segment(inboxId))/rules/matches", query: query))
    }

    /// `POST /v1/rules/:id/apply`: does a rule's actions to mail the inbox holds, and answers once all of it is done
    /// here. `threadIds` are sorted whatever the person did with them by hand; `all` is every thread that is the rule's
    /// mail, but for what they sorted by hand. `conflict` for a rule that is off.
    public func applyRule(id: String, threadIds: [String] = [], all: Bool = false) async throws -> ApplyRuleResult {
        struct Body: Encodable {
            var threadIds: [String]?
            var all: Bool?
        }
        let body = Body(threadIds: threadIds.isEmpty ? nil : threadIds, all: all ? true : nil)
        var request = try request(.post, "/v1/rules/\(Self.segment(id))/apply", body: body)
        request.timeoutInterval = Self.longWork
        return try await send(request)
    }
}
