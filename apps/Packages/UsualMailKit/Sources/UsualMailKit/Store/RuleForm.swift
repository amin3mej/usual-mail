import Foundation
import Observation

/// A rule as the person makes or changes it (docs/contract-rules.md): whose mail it is for, and what always happens to
/// that mail. Nothing is kept until `save`.
@MainActor
@Observable
public final class RuleForm {
    /// Where the rule puts the mail.
    public enum Place: Hashable, Sendable, CaseIterable {
        /// Where it would be without the rule.
        case asUsual
        case archive, toReply, pinned, trash
    }

    /// Whether the mail is a task.
    public enum TaskChoice: Hashable, Sendable, CaseIterable {
        /// As the server's AI reads it.
        case asUsual
        case always, never
    }

    public let inboxId: String
    /// The rule being changed; nil for a new one.
    public let rule: Rule?
    /// The mail it was opened from, which the rule sorts whatever the person did with it by hand.
    public let mailID: String?
    private let mailSubject: String?

    /// Whose mail it can be for, the subject's words apart: the one it began with first.
    public private(set) var choices: [RuleMatch]
    public var whose: RuleMatch
    /// Words the subject has to have; none when it is empty.
    public var subject: String
    /// What the mail is; nil leaves that to the server's AI.
    public var category: Category?
    public var place: Place
    public var marksRead: Bool
    public var task: TaskChoice
    /// Whether it also sorts the mail already here.
    public var sortsPresent = false

    /// What the sender is called, when that is known.
    public private(set) var name: String?
    public private(set) var isSaving = false
    public private(set) var refusal: String?

    /// How much of the inbox's mail each match fits, as far as the server has said, and those it is being asked.
    private var fits: [RuleMatch: RuleMatches] = [:]
    @ObservationIgnored private var asked: Set<RuleMatch> = []
    @ObservationIgnored private var hasLooked = false
    /// What the rule does that the form has no choice for, such as letting the sender in. It stays as it is.
    private let others: [ActionInput]
    /// The task's own details, when the rule being changed gives any.
    private let taskDetails: TaskInput?
    /// What the rule being changed did when it was opened.
    private let first: Deeds?

    /// A new rule for a sender, opened from one of their mails or from their page. It starts as the person's own rule
    /// for exactly them does, whose place it will take, or else from the category they chose for the mail.
    public init(for sender: SenderKey, name: String?, mail: MailThread? = nil, in store: MailStore) {
        let whose = RuleMatch(from: sender.address)
        let own = store.ownRule(for: whose, in: sender.inboxId)
        let deeds = Deeds(own?.then ?? [])
        inboxId = sender.inboxId
        rule = nil
        (mailID, mailSubject) = (mail?.id, mail?.subject)
        choices = [whose]
        self.whose = whose
        subject = ""
        category = deeds.category ?? (mail?.categorizedBy == .person ? mail?.category : nil)
        (place, marksRead, task) = (deeds.place, deeds.marksRead, deeds.task)
        (others, taskDetails) = (deeds.others, deeds.taskDetails)
        first = nil
        self.name = name
    }

    /// Changes a rule, opened from Settings or from a mail it sorted.
    public init(changing rule: Rule, mail: MailThread? = nil) {
        var whose = rule.match
        whose.subjectContains = nil
        let deeds = Deeds(rule.then)
        inboxId = rule.inboxId
        self.rule = rule
        (mailID, mailSubject) = (mail?.id, mail?.subject)
        choices = [whose]
        self.whose = whose
        subject = rule.match.subjectContains ?? ""
        (category, place, marksRead, task) = (deeds.category, deeds.place, deeds.marksRead, deeds.task)
        (others, taskDetails) = (deeds.others, deeds.taskDetails)
        first = deeds
        name = mail.flatMap { Self.name(of: rule.match.from, in: $0) }
    }

    // MARK: What it will be

    public var match: RuleMatch { matching(whose) }

    private func matching(_ choice: RuleMatch) -> RuleMatch {
        var match = choice
        let words = subject.trimmingCharacters(in: .whitespacesAndNewlines)
        match.subjectContains = words.isEmpty ? nil : words
        return match
    }

    /// Whether it says anything about tasks: archived or thrown away, the mail is none.
    public var asksTasks: Bool { place != .archive && place != .trash }

    /// What it does, in the order it is done.
    public var then: [ActionInput] {
        if let rule, deeds == first { return rule.then }
        return deeds.actions(asksTasks: asksTasks)
    }

    private var deeds: Deeds {
        Deeds(
            category: category, place: place, marksRead: marksRead, task: task, others: others,
            taskDetails: taskDetails)
    }

    /// The rule as a sentence, its own while nothing in it is changed. Nil while it does nothing.
    public var sentence: String? {
        guard !then.isEmpty else { return nil }
        if let rule, match == rule.match, then == rule.then { return rule.text }
        return RuleWords.sentence(match: match, name: name, then: then)
    }

    public var canSave: Bool { !then.isEmpty && match != RuleMatch() }

    /// Whether it sorts mail once it is saved: a rule that is off stays off. Saving an agent's suggestion accepts it.
    public var sorts: Bool { rule.map { $0.enabled || $0.isSuggestion } ?? true }

    /// Whether it fits the mail it was opened from: whose mail it is for came from that one, but its subject may lack
    /// the words asked for.
    private var fitsItsMail: Bool {
        guard let mailSubject else { return false }
        return match.subjectContains.map { mailSubject.lowercased().contains($0.lowercased()) } ?? true
    }

    /// Whether saving it sorts the mail it was opened from.
    public var sortsItsMail: Bool { fitsItsMail && sorts }

    /// Whether saving it archives the mail it was opened from, or throws it away.
    public var takesItsMailAway: Bool { sortsItsMail && !asksTasks }

    /// The person's other rule for exactly the same mail, whose place this one takes.
    public func replaces(in store: MailStore) -> Rule? {
        store.ownRule(for: match, in: inboxId, but: rule?.id)
    }

    // MARK: The mail already here

    /// How many mails already here a choice fits, with the subject's words; nil until the server has said. The server
    /// leaves out those the person wrote in, which can be the one it was opened from.
    public func count(of choice: RuleMatch) -> Int? {
        fits[matching(choice)].map { max($0.threads, fitsItsMail ? 1 : 0) }
    }

    /// The mail already here the rule could sort too: nil when there is none but the one it was opened from, for a rule
    /// that is off, and until the server has said.
    public var present: RuleMatches? {
        guard sorts, let fits = fits[match], fits.threads > 0 else { return nil }
        return fits.threads == 1 && fits.newest.first?.id == mailID ? nil : fits
    }

    /// Offers who else the rule can be for beside one address: everyone at its domain, unless anybody can have an
    /// address there, and the mailing list the mail came on.
    public func look(in store: MailStore) async {
        guard store.makesRules, !hasLooked else { return }
        hasLooked = true
        async let first: Void = count(in: store)
        async let list = listID(in: store)
        if let address = whose.from, whose == RuleMatch(from: address), let at = address.lastIndex(of: "@") {
            let domain = RuleMatch(domain: String(address[address.index(after: at)...]))
            await count([domain], in: store)
            if let found = fits[domain], found.anyone != true { choices.append(domain) }
        }
        if let list = await list { choices.append(RuleMatch(listId: list)) }
        await first
        await count(in: store)
    }

    /// The mailing list the mail came on, unless the rule is for one already.
    private func listID(in store: MailStore) async -> String? {
        guard let mailID, whose.listId == nil else { return nil }
        return await store.detail(threadID: mailID)?.messages.first { !$0.outgoing }?.listId
    }

    /// Asks the server how much mail each choice fits with the subject's words as they are now.
    public func count(in store: MailStore) async {
        guard store.makesRules else { return }
        await count(choices.map(matching), in: store)
    }

    private func count(_ matches: [RuleMatch], in store: MailStore) async {
        let (client, inboxId) = (store.client, inboxId)
        await withTaskGroup(of: (RuleMatch, RuleMatches?).self) { group in
            for match in matches where match != RuleMatch() && fits[match] == nil && !asked.contains(match) {
                asked.insert(match)
                group.addTask { (match, try? await client.ruleMatches(inboxId: inboxId, match: match)) }
            }
            for await (match, found) in group {
                asked.remove(match)
                guard let found else { continue }
                fits[match] = found
                name = name ?? found.newest.lazy.compactMap { Self.name(of: match.from, in: $0) }.first
            }
        }
    }

    /// What a mail calls the sender at `address`.
    private static func name(of address: String?, in mail: MailThread) -> String? {
        mail.participants.first { $0.email.lowercased() == address }?.name
    }

    // MARK: Saving

    /// Keeps it, and sorts the mail asked for. True once the server kept the rule, or when there was nothing to keep;
    /// false with `refusal` in words.
    public func save(in store: MailStore) async -> Bool {
        guard !isSaving, canSave, let text = sentence else { return false }
        refusal = nil
        let all = sortsPresent && present != nil
        if let rule, match == rule.match, then == rule.then, !all, !rule.isSuggestion { return true }
        isSaving = true
        defer { isSaving = false }
        let shown = store.problem?.id
        let draft = RuleDraft(inboxId: inboxId, text: text, match: match, then: then)
        let mail = mailID.map { [$0] } ?? []
        if await store.keepRule(draft, changing: rule, sorting: mail, all: all) { return true }
        refusal = store.takeRefusal(since: shown) ?? "Your server didn't keep this. Try again."
        return false
    }

    /// Deletes the rule being changed. True once it is gone; false with `refusal` in words.
    public func remove(in store: MailStore) async -> Bool {
        guard let rule else { return false }
        refusal = await store.deleteRule(rule)
        return refusal == nil
    }
}

/// What a rule does, as the form's choices.
private struct Deeds: Equatable {
    var category: Category?
    var place = RuleForm.Place.asUsual
    var marksRead = false
    var task = RuleForm.TaskChoice.asUsual
    var others: [ActionInput] = []
    var taskDetails: TaskInput?

    init(
        category: Category?, place: RuleForm.Place, marksRead: Bool, task: RuleForm.TaskChoice, others: [ActionInput],
        taskDetails: TaskInput?
    ) {
        self.category = category
        self.place = place
        self.marksRead = marksRead
        self.task = task
        self.others = others
        self.taskDetails = taskDetails
    }

    init(_ actions: [ActionInput]) {
        for action in actions {
            switch action {
            case .categorize(let category): self.category = category
            case .done: place = .archive
            case .stack(.replyLater): place = .toReply
            case .stack(.setAside): place = .pinned
            case .trash: place = .trash
            case .read: marksRead = true
            case .task(let details): (task, taskDetails) = (.always, details)
            case .notTask: task = .never
            default: others.append(action)
            }
        }
    }

    /// Where the mail goes comes last: in the trash nothing more is done to it.
    func actions(asksTasks: Bool) -> [ActionInput] {
        var actions = category.map { [ActionInput.categorize($0)] } ?? []
        actions += others
        if asksTasks {
            switch task {
            case .asUsual: break
            case .always: actions.append(.task(taskDetails))
            case .never: actions.append(.notTask)
            }
        }
        if marksRead { actions.append(.read) }
        switch place {
        case .asUsual: break
        case .archive: actions.append(.done)
        case .toReply: actions.append(.stack(.replyLater))
        case .pinned: actions.append(.stack(.setAside))
        case .trash: actions.append(.trash)
        }
        return actions
    }
}
