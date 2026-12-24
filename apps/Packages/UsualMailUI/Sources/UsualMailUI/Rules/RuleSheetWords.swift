import UsualMailKit

/// What the sheet for a rule says.
enum RuleSheetWords {
    static let whose = "Mail from"
    static let what = "What happens to it"
    static let nothing = "Choose what happens to it."
    static let subject = "Subject has"
    static let anySubject = "anything"
    static let newest = "Newest already here"

    static func title(_ rule: Rule?) -> String {
        guard let rule else { return "New rule" }
        guard rule.isSuggestion else { return "Change rule" }
        return if case .agent(_, let name) = rule.createdBy, !name.isEmpty { "Suggested by \(name)" } else {
            "Suggested rule"
        }
    }

    @MainActor
    static func save(_ form: RuleForm) -> String {
        form.rule?.isSuggestion == true ? "Use this rule" : "Save"
    }

    @MainActor
    static func saving(_ form: RuleForm) -> String { form.sortsPresent ? "Sorting…" : "Saving…" }

    /// Whose mail a choice is for, and under it the address or list it goes by.
    static func who(_ choice: RuleMatch, name: String?) -> (title: String, detail: String?) {
        if let address = choice.from, choice == RuleMatch(from: address) {
            let name = HomeWords.oneLine(name ?? "")
            return name.isEmpty || name.lowercased() == address ? (address, nil) : (name, address)
        }
        if let domain = choice.domain, choice == RuleMatch(domain: domain) { return ("Everyone at \(domain)", nil) }
        if let list = choice.listId, choice == RuleMatch(listId: list) { return ("The mailing list", list) }
        return (RuleWords.whose(choice, name: name), nil)
    }

    /// One of the newest mails it would sort.
    static func line(_ mail: MailThread) -> String {
        let subject = HomeWords.oneLine(mail.subject)
        return subject.isEmpty ? "(no subject)" : subject
    }

    static func count(_ mails: Int) -> String {
        switch mails {
        case 0: "none here"
        case 1: "1 mail"
        default: "\(mails) mails"
        }
    }

    /// The kinds of mail a person can say it is, as moving a mail offers them, and the rule's own.
    static func categories(with own: UsualMailKit.Category?) -> [UsualMailKit.Category?] {
        let offered: [UsualMailKit.Category?] = [nil] + RowMenu.destinations
        return offered.contains(own) ? offered : offered + [own]
    }

    static func category(_ category: UsualMailKit.Category?) -> String {
        category.map(WhyWords.title) ?? usual
    }

    static func place(_ place: RuleForm.Place) -> String {
        switch place {
        case .asUsual: usual
        case .archive: "Archive"
        case .toReply: "To reply"
        case .pinned: "Pinned"
        case .trash: "Trash"
        }
    }

    static func task(_ task: RuleForm.TaskChoice) -> String {
        switch task {
        case .asUsual: usual
        case .always: "Always"
        case .never: "Never"
        }
    }

    private static let usual = "As usual"

    /// When it sorts.
    @MainActor
    static func when(_ form: RuleForm) -> String {
        if !form.sorts { return "This rule is off, so it sorts nothing until you turn it on." }
        return form.sortsItsMail
            ? "This mail is sorted at once, and new mail as it comes." : "New mail is sorted as it comes."
    }

    static func present(_ mails: Int, place: RuleForm.Place) -> String {
        let what = mails == 1 ? "the mail already here" : "the \(mails) mails already here"
        return place == .trash ? "Also move \(what) to Trash" : "Also sort \(what)"
    }

    /// What sorting the mail already here leaves alone: a rule brings nothing back from the archive.
    @MainActor
    static func left(_ form: RuleForm) -> String {
        let bringsBack = form.place == .toReply || form.place == .pinned || (form.asksTasks && form.task == .always)
        return bringsBack
            ? "Archived mail stays there, and so does what you sorted by hand. Undo takes it all back."
            : "What you sorted by hand stays. Undo takes it all back."
    }

    /// About the person's other rule for the same mail, whose place `form`'s takes.
    @MainActor
    static func replaces(_ rule: Rule, by form: RuleForm) -> String {
        rule.then == form.then
            ? "You already have this rule." : "Takes the place of “\(HomeWords.oneLine(rule.text))”."
    }

    static func remove(_ rule: Rule) -> String { rule.isSuggestion ? "Dismiss suggestion" : "Remove rule" }

    /// What is asked before a rule goes for good, which nothing takes back.
    static func question(_ rule: Rule) -> Question {
        rule.isSuggestion
            ? Question(
                title: "Dismiss this suggestion?", words: "It is gone for good, though an agent may suggest it again.",
                button: "Dismiss")
            : Question(
                title: "Remove this rule?",
                words: "It stops sorting mail and is gone for good. Mail it already sorted stays where it is.",
                button: "Remove")
    }
}
