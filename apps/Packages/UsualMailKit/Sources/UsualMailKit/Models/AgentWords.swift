import Foundation

/// What an agent may do and what it did, in the words the dashboard and the command line show: core's
/// (`core/src/agent-words.ts`), which `AgentLogWordsTests` holds these to.
public enum AgentWords {
    /// "Read and draft"; a level of a newer server's, as it calls it.
    public static func name(_ level: AgentLevel) -> String {
        switch level {
        case .read: "Read"
        case .draft: "Read and draft"
        case .act: "Read, draft and act"
        case .unknown(let raw): raw.prefix(1).uppercased() + raw.dropFirst()
        }
    }

    /// What it lets an agent do. Nil for a level of a newer server's.
    public static func explain(_ level: AgentLevel) -> String? {
        switch level {
        case .read: "List, search and open the inbox's mail and files."
        case .draft: "Also leave drafts there for you. Only you can send them."
        case .act: "Also sort mail, mark it done and suggest rules, as far as the inbox's trust lets it."
        case .unknown: nil
        }
    }

    /// What an entry says, but for its inbox and its time: "Opened “Quarterly plan”", "Searched for “invoice”: 3
    /// mails".
    public static func log(_ entry: AgentLogEntry) -> String {
        let words = entry.words ?? ""
        let times = entry.count > 1 ? ", \(entry.count) times" : ""
        switch entry.kind {
        case .listed:
            return words == "brief" ? "Read a brief" : "Looked at \(list(words)): \(amount(entry.count, in: words))"
        case .searched:
            let asked = words.isEmpty ? "Searched" : "Searched for \(quoted(words))"
            return "\(asked): \(entry.count == 0 ? "nothing found" : amount(entry.count))"
        case .opened: return "Opened \(subject(entry))\(times)"
        case .file: return "Opened \(words.isEmpty ? "a file" : "the file \(quoted(words))")\(times)"
        case .followed: return "Listened for new mail and changes"
        case .drafted: return words.isEmpty ? "Wrote a draft" : "Wrote a draft, \(quoted(words))"
        case .undrafted: return words.isEmpty ? "Deleted a draft" : "Deleted a draft, \(quoted(words))"
        case .acted: return about(mails(entry), deed(words).did)
        case .proposed: return "Asked to \(about(mails(entry), deed(words).wants))"
        case .undid:
            guard entry.threadId == nil else { return "Undid a change to \(subject(entry))" }
            return "Undid \(entry.count == 1 ? "a change" : "\(entry.count) changes")"
        case .rule: return "Changed the rules: \(quoted(words))"
        case .guide: return "Changed the guide"
        case .brief: return "Wrote a brief"
        case .unknown: return "Did something this version can't name"
        }
    }

    // MARK: Lists

    private static let lists: [String: String] = [
        "home": "Home",
        "waiting": "Snoozed",
        "screening": "Screening",
        "tasks": "Tasks",
        "answers": "To reply",
        "handled": "Handled",
        "triage": "mail to sort",
        "drafts": "Drafts",
        "category:conversation": "conversations",
        "category:newsletter": "newsletters",
        "category:invoice": "invoices",
        "category:receipt": "receipts",
        "category:notification": "updates",
        "category:otp": "one-time codes",
        "category:unknown": "mail not sorted yet",
        "stack:reply_later": "Reply later",
        "stack:set_aside": "Pinned",
    ]

    /// A list's name; several categories in one by all of theirs, and one that isn't known here as "a list".
    private static func list(_ list: String) -> String {
        let kind = "category:"
        if list.hasPrefix(kind) {
            let names = list.dropFirst(kind.count).split(separator: ",", omittingEmptySubsequences: false)
                .map { lists["\(kind)\($0)"] }
            if names.count > 1, !names.contains(nil) { return names.compactMap(\.self).joined(separator: " and ") }
        }
        return lists[list] ?? "a list"
    }

    private static func amount(_ count: Int, in list: String = "") -> String {
        guard count != 0 else { return "nothing there" }
        let one =
            switch list {
            case "drafts": "draft"
            case "handled": "change"
            default: "mail"
            }
        return count == 1 ? "1 \(one)" : "\(count) \(one)s"
    }

    // MARK: Deeds

    /// An action done, and asked for, about `it`: a mail's subject in quotes, or how many mails.
    private typealias Deed = (did: String, wants: String)
    private static let it = "{it}"

    private static let deeds: [String: Deed] = [
        "decide": ("Sorted {it}", "sort {it}"),
        "done": ("Marked {it} done", "mark {it} done"),
        "not_done": ("Marked {it} not done", "mark {it} not done"),
        "read": ("Marked {it} read", "mark {it} read"),
        "unread": ("Marked {it} unread", "mark {it} unread"),
        "stack:reply_later": ("Put {it} in Reply later", "put {it} in Reply later"),
        "stack:set_aside": ("Pinned {it}", "pin {it}"),
        "unstack": ("Took {it} out of Reply later or Pinned", "take {it} out of Reply later or Pinned"),
        "come_back": ("Snoozed {it}", "snooze {it}"),
        "cancel_come_back": ("Ended the snooze of {it}", "end the snooze of {it}"),
        "allow_sender": ("Let the sender of {it} in", "let the sender of {it} in"),
        "block_sender": ("Blocked the sender of {it}", "block the sender of {it}"),
        "trash": ("Moved {it} to the trash", "move {it} to the trash"),
        "task": ("Added {it} to Tasks", "add {it} to Tasks"),
        "not_task": ("Took {it} off Tasks", "take {it} off Tasks"),
        "no_answer": ("Marked {it} as needing no reply", "mark {it} as needing no reply"),
    ]

    /// An action by its words; one that isn't known here only says that something was changed.
    private static func deed(_ words: String) -> Deed {
        let sorted = "categorize:"
        if words.hasPrefix(sorted), let list = lists["category:\(words.dropFirst(sorted.count))"] {
            return ("Put {it} in \(list)", "put {it} in \(list)")
        }
        return deeds[words] ?? ("Changed {it}", "change {it}")
    }

    private static func about(_ mail: String, _ deed: String) -> String {
        deed.replacingOccurrences(of: it, with: mail)
    }

    /// The mail an entry is about, or how many.
    private static func mails(_ entry: AgentLogEntry) -> String {
        guard entry.threadId == nil else { return subject(entry) }
        return entry.count == 1 ? "1 mail" : "\(entry.count) mails"
    }

    private static func subject(_ entry: AgentLogEntry) -> String {
        guard let subject = entry.subject else { return "a mail that is gone" }
        let isBlank = subject.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        return isBlank ? "a mail without a subject" : quoted(subject)
    }

    private static func quoted(_ text: String) -> String { "“\(text)”" }
}
