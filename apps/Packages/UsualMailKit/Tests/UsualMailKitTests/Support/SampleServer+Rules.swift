import Foundation
import Testing

@testable import UsualMailKit

/// The stand-in server's rules (docs/contract.md, "Rules and learning"): listed by inbox, made, changed and deleted.
/// Since 0.4.0 (`State.bulk`) also how much mail a match fits, and sorting it by a rule (docs/contract-rules.md): a
/// thread is a match's mail by its first message from outside; the threads named are sorted whatever was done by hand,
/// and `all` leaves those a person categorized; what one call did is a batch of the rule's records.
extension SampleServer {
    /// The rules' routes, or nil for any other.
    func rulesReply(method: String, parts: [String], query: [String: String], body: Data) throws -> StubReply? {
        if parts.count >= 4, parts[1] == "inboxes", parts[3] == "rules" {
            switch (method, parts.dropFirst(4).first) {
            case ("GET", nil): return .json(data.rules.filter { $0.inboxId == parts[2] })
            case ("POST", nil):
                return .json(make(try MailJSON.decoder().decode(NewRule.self, from: body), in: parts[2]))
            case ("GET", "matches") where state.withLock(\.bulk): return .json(matches(query, in: parts[2]))
            default: return nil
            }
        }
        guard parts.count >= 3, parts[1] == "rules" else { return nil }
        switch (method, parts.dropFirst(3).first) {
        case ("PATCH", nil):
            let patch = try MailJSON.decoder().decode(RulePatch.self, from: body)
            return updateRule(parts[2], patch).map { .json($0) } ?? .error("not_found", "No rule", status: 404)
        case ("DELETE", nil):
            let removed = state.withLock { state in
                let count = state.data.rules.count
                state.data.rules.removeAll { $0.id == parts[2] }
                return count != state.data.rules.count
            }
            return removed ? .noContent : .error("not_found", "No rule", status: 404)
        case ("POST", "apply") where state.withLock(\.bulk):
            return apply(parts[2], try MailJSON.decoder().decode(Named.self, from: body))
        default: return nil
        }
    }

    private struct NewRule: Decodable {
        var text: String
        var match: RuleMatch
        var then: [ActionInput]
    }

    private struct Named: Decodable {
        var threadIds: [String]?
        var all: Bool?
    }

    private func make(_ rule: NewRule, in inboxId: String) -> Rule {
        state.withLock { state in
            state.nextID += 1
            let rule = Rule(
                id: "rul_\(state.nextID)", inboxId: inboxId, text: rule.text, match: rule.match, then: rule.then,
                source: .person, createdBy: .person(deviceId: "dev_test"), createdAt: state.data.now)
            state.data.rules.append(rule)
            return rule
        }
    }

    private func updateRule(_ id: String, _ patch: RulePatch) -> Rule? {
        state.withLock { state in
            guard let index = state.data.rules.firstIndex(where: { $0.id == id }) else { return nil }
            state.data.rules[index].text = patch.text ?? state.data.rules[index].text
            state.data.rules[index].match = patch.match ?? state.data.rules[index].match
            state.data.rules[index].then = patch.then ?? state.data.rules[index].then
            state.data.rules[index].enabled = patch.enabled ?? state.data.rules[index].enabled
            state.data.rules[index].version += 1
            return state.data.rules[index]
        }
    }

    /// Changes a rule as the server would (raising its version) and returns the new copy, for events.
    func changeRule(_ id: String, _ change: (inout Rule) -> Void) -> Rule {
        state.withLock { state in
            let index = state.data.rules.firstIndex { $0.id == id }!
            change(&state.data.rules[index])
            state.data.rules[index].version += 1
            return state.data.rules[index]
        }
    }

    private func matches(_ query: [String: String], in inboxId: String) -> RuleMatches {
        let match = RuleMatch(
            from: query["from"], domain: query["domain"], listId: query["listId"],
            subjectContains: query["subjectContains"], to: query["to"],
            automated: query["automated"].map { $0 == "true" })
        return state.withLock { state in
            let mail = SampleServer.mail(of: match, in: inboxId, state.data).sorted {
                $0.lastMessageAt > $1.lastMessageAt
            }
            let anyone = match.domain.map(state.anyonesDomains.contains) == true
            return RuleMatches(
                threads: mail.count, newest: Array(mail.prefix(3)), anyone: anyone ? true : nil)
        }
    }

    private static func mail(of match: RuleMatch, in inboxId: String, _ data: SampleData) -> [MailThread] {
        data.threads.filter { thread in
            guard thread.inboxId == inboxId, !thread.trashed,
                let mail = data.messages.first(where: { $0.threadId == thread.id && !$0.outgoing })
            else { return false }
            let from = mail.from.email.lowercased()
            return match.from.map { $0 == from } != false
                && match.domain.map { from.hasSuffix("@\($0)") || from.hasSuffix(".\($0)") } != false
                && match.listId.map { $0 == mail.listId } != false
                && match.subjectContains.map { mail.subject.localizedCaseInsensitiveContains($0) } != false
                && match.to.map { address in mail.to.contains { $0.email.lowercased() == address } } != false
        }
    }

    private func apply(_ id: String, _ named: Named) -> StubReply {
        state.withLock { state in
            guard let at = state.data.rules.firstIndex(where: { $0.id == id }) else {
                return .error("not_found", "No rule", status: 404)
            }
            let rule = state.data.rules[at]
            guard rule.enabled else { return .error("conflict", "This rule is off. Turn it on first.", status: 409) }
            let mail = SampleServer.mail(of: rule.match, in: rule.inboxId, state.data)
            let ids = Set(
                mail.filter {
                    named.threadIds?.contains($0.id) == true || named.all == true && $0.categorizedBy != .person
                }
                .map(\.id))
            state.nextID += 1
            let batch = "bat_\(state.nextID)"
            var changed: Set<String> = []
            for index in state.data.threads.indices where ids.contains(state.data.threads[index].id) {
                for action in rule.then {
                    let thread = state.data.threads[index]
                    guard thread.applying(action, by: .rule) != thread else { continue }
                    SampleServer.record(action, on: index, by: .rule(ruleId: id), batch: batch, in: &state)
                    changed.insert(thread.id)
                }
            }
            state.data.rules[at].hits += changed.count
            state.data.rules[at].version += 1
            return .json(
                ApplyRuleResult(
                    batch: changed.isEmpty ? nil : batch, changed: changed.count, rule: state.data.rules[at]))
        }
    }
}
