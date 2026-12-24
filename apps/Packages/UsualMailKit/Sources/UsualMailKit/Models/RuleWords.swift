import Foundation

/// A rule as a plain sentence, which is its `text` when an app makes or changes it: "Mail from Parcelway
/// (updates@parcelway.example) is an update, marked as read and archived". The rules made by answering the server's
/// question after a correction read the same.
public enum RuleWords {
    /// `name` is what the match's sender is called, when that is known.
    public static func sentence(match: RuleMatch, name: String? = nil, then: [ActionInput]) -> String {
        "\(whose(match, name: name)) is \(list(then.map(what)))"
    }

    /// Whose mail: "Mail from everyone at parcelway.example with “shipped” in the subject".
    public static func whose(_ match: RuleMatch, name: String? = nil) -> String {
        var words =
            switch match.automated {
            case true?: "Automatic mail"
            case false?: "Personal mail"
            case nil: "Mail"
            }
        if let from = match.from { words += " from \(sender(from, name: name))" }
        if let domain = match.domain { words += " from everyone at \(domain)" }
        if let list = match.listId { words += match.from == nil ? " from the list \(list)" : " on the list \(list)" }
        if let to = match.to { words += " to \(to)" }
        if let subject = match.subjectContains { words += " with “\(line(subject, longest: 80))” in the subject" }
        return words
    }

    private static func sender(_ address: String, name: String?) -> String {
        let name = line(name ?? "", longest: 40)
        return name.isEmpty || name.lowercased() == address ? address : "\(name) (\(address))"
    }

    private static func what(_ action: ActionInput) -> String {
        switch action {
        case .categorize(let category): kind(category)
        case .done: "archived"
        case .read: "marked as read"
        case .stack(.replyLater): "put in To reply"
        case .stack(.setAside): "pinned"
        case .trash: "moved to Trash"
        case .task: "a task"
        case .notTask: "never a task"
        case .allowSender: "let in"
        case .blockSender: "blocked"
        // A newer server's.
        default: "more"
        }
    }

    private static func kind(_ category: Category) -> String {
        switch category {
        case .conversation: "a conversation"
        case .newsletter: "a newsletter"
        case .invoice: "an invoice"
        case .receipt: "a receipt"
        case .notification: "an update"
        case .otp: "a one-time code"
        default: "sorted as \(category.rawValue)"
        }
    }

    /// "a newsletter, archived and marked as read".
    private static func list(_ words: [String]) -> String {
        guard let last = words.last, words.count > 1 else { return words.first ?? "" }
        return words.dropLast().joined(separator: ", ") + " and " + last
    }

    /// As one line of at most `longest` characters.
    private static func line(_ text: String, longest: Int) -> String {
        let line = text.split(whereSeparator: { $0.isWhitespace || $0.isNewline }).joined(separator: " ")
        return line.count > longest ? line.prefix(longest - 1).trimmingCharacters(in: .whitespaces) + "…" : line
    }
}
