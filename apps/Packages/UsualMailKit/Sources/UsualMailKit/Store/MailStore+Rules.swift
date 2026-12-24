import Foundation

/// What an inbox has learned (docs/contract.md, "Rules and learning"): its rules turned on and off and deleted, and
/// one made or changed, which can sort the mail already here too (docs/contract-rules.md).
extension MailStore {
    /// Whether the person makes rules here: on a server that says how much mail one fits and sorts it, since 0.4.0.
    public var makesRules: Bool { serverInfo?.ruleMatches == true }

    /// The person's own rule for exactly the mail `match` fits, while it is on: the one checked first.
    func ownRule(for match: RuleMatch, in inboxId: String, but id: String? = nil) -> Rule? {
        lists.rules(inbox: inboxId).last { $0.match == match && $0.isOwn && $0.enabled && $0.id != id }
    }

    /// Turns a rule on or off. Only a person may turn a rule on, and this device is a person's: turning on an
    /// agent's rule accepts its suggestion. Waits for the server and keeps its answer. A refusal returns its words.
    @discardableResult
    public func setRule(_ rule: Rule, enabled: Bool) async -> String? {
        await asked { store in
            await store.save(rule: try await store.client.updateRule(id: rule.id, patch: RulePatch(enabled: enabled)))
        }
    }

    /// Deletes a rule, for example an agent's suggestion the person turns down. A refusal returns its words.
    @discardableResult
    public func deleteRule(_ rule: Rule) async -> String? {
        await asked { try await $0.remove(rule: rule) }
    }

    /// Does what the person asked for; a refusal is reported, and its words returned.
    func asked(_ change: (MailStore) async throws -> Void) async -> String? {
        do {
            try await change(self)
            return nil
        } catch {
            report(error)
            return (error as? APIError)?.message ?? error.localizedDescription
        }
    }

    /// Keeps a rule the person made, or changed (`former`), and sorts mail already here by it: `threadIDs` whatever
    /// they did with them, and with `all` every other mail it is for. It takes the place of their other rules for
    /// exactly the same mail. All of it is one step of undo. Returns whether the server kept the rule; when only the
    /// sorting failed, the strip says so (`refusedAsk`).
    @discardableResult
    func keepRule(
        _ draft: RuleDraft, changing former: Rule? = nil, sorting threadIDs: [String] = [], all: Bool = false
    ) async -> Bool {
        let order = askBegan()
        defer { askEnded() }
        var kept: RecentAction.KeptRule
        do {
            if let former {
                // An agent's suggestion the person made their own is accepted by that.
                let patch = RulePatch(
                    text: draft.text, match: draft.match, then: draft.then, enabled: former.isSuggestion ? true : nil)
                kept = .init(rule: try await client.updateRule(id: former.id, patch: patch), former: former)
            } else {
                kept = .init(rule: try await client.createRule(draft))
            }
        } catch {
            report(error)
            return false
        }
        await save(rule: kept.rule)
        for other in lists.rules(inbox: draft.inboxId)
        where other.id != kept.rule.id && other.match == kept.rule.match && other.isOwn && other.enabled {
            if await deleteRule(other) == nil { kept.replaced.append(other) }
        }
        var refusal: (any Error)?
        if kept.rule.enabled, all || !threadIDs.isEmpty {
            do {
                let result = try await client.applyRule(id: kept.rule.id, threadIds: threadIDs, all: all)
                (kept.batch, kept.changed, kept.rule) = (result.batch, result.changed, result.rule)
                await save(rule: result.rule)
            } catch {
                refusal = error
            }
        }
        remember(RecentAction(rule: kept), order: order)
        if let refusal, let action = kept.rule.then.first {
            report(refusal, of: action, count: threadIDs.count, order: order, asked: true, byRule: true)
        }
        return true
    }

    /// Puts the rules back as they were before the person kept one.
    func putBack(_ kept: RecentAction.KeptRule) async throws {
        if let former = kept.former {
            let patch = RulePatch(
                text: former.text, match: former.match, then: former.then, enabled: former.enabled)
            do {
                await save(rule: try await client.updateRule(id: former.id, patch: patch))
            } catch let error as APIError where error.code == .notFound {
                // Deleted since, so there is nothing to put back.
            }
        } else {
            try await remove(rule: kept.rule)
        }
        for rule in kept.replaced {
            let draft = RuleDraft(inboxId: rule.inboxId, text: rule.text, match: rule.match, then: rule.then)
            await save(rule: try await client.createRule(draft))
        }
    }

    private func save(rule: Rule) async {
        await write(RefreshKeep(rules: [rule.id])) { try $0.upsert(rules: [rule]) }
        await reloadLists()
    }

    private func remove(rule: Rule) async throws {
        do {
            try await client.deleteRule(id: rule.id)
        } catch let error as APIError where error.code == .notFound {
            // Already gone on the server.
        }
        let id = rule.id
        await write(RefreshKeep(rules: [id])) { try $0.deleteRule(id: id) }
        await reloadLists()
    }
}
