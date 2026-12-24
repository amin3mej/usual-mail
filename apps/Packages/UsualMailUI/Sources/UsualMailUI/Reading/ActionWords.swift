import Foundation
import UsualMailKit

/// What an action did, or didn't, in a few words: the undo strip's.
enum ActionWords {
    /// What it did to one mail.
    static func done(_ action: ActionInput) -> String {
        switch action {
        case .done: "Archived."
        case .read: "Marked as read."
        case .unread: "Marked as unread."
        case .stack(.replyLater): "Moved to To reply."
        case .stack(.setAside): "Pinned."
        // The action doesn't say which stack it left, so neither can the strip.
        case .unstack: "Taken off its list."
        case .comeBack(let at, let ifNoReply): "Snoozed \(time(at, ifNoReply: ifNoReply))."
        case .cancelComeBack: "Unsnoozed."
        case .categorize(.newsletter): "Moved to the feed."
        case .categorize(.invoice): "Moved to the paper trail as an invoice."
        case .categorize(.receipt): "Moved to the paper trail as a receipt."
        case .categorize(.conversation): "Moved to Home."
        case .categorize(.notification): "Moved to Updates."
        case .task: "Added to Tasks."
        case .notTask: "Not a task."
        case .noAnswer: "\(OwedWords.settled)."
        case .trash: "Removed."
        case .allowSender: "Let in."
        case .blockSender: "Blocked."
        default: "Done."
        }
    }

    /// What it did to as many mails as it was: "Archived 14 mails.", "Marked 14 mails from GitHub as read.".
    /// `namesSender`: false leaves out who they are all from, where there is no room for it.
    static func done(_ action: RecentAction, namesSender: Bool = true) -> String {
        if let words = action.words { return words }
        if let rule = action.rule { return kept(rule) }
        guard action.count > 1 || action.sender != nil else { return done(action.action) }
        return Deed(action.action).words(
            \.past, count: action.count, from: namesSender ? action.sender?.name : nil) + "."
    }

    /// "Rule made, and 127 mails sorted.".
    private static func kept(_ rule: RecentAction.KeptRule) -> String {
        let what =
            switch rule.former {
            case nil: "Rule made"
            case let former? where former.isSuggestion: "Rule turned on"
            default: "Rule changed"
            }
        return switch rule.changed {
        case ...0: "\(what)."
        case 1: "\(what), and one mail sorted."
        default: "\(what), and \(rule.changed) mails sorted."
        }
    }

    /// What didn't happen, and why.
    static func refused(_ ask: RefusedAsk) -> String {
        let what: String
        if ask.byRule {
            // The rule itself stands, and of what it did to the mail here some may.
            if case .mailbox(let why) = ask.reason {
                let what = "The rule is kept, but the mailbox refused some of its sorting"
                return said(why).map { "\(what). It said: \($0)" } ?? "\(what)."
            }
            what = "The rule is kept, but the mail already here couldn't be sorted"
        } else {
            what = "Couldn't " + Deed(ask.action).words(\.plain, count: ask.count, from: ask.sender, the: true)
        }
        return switch ask.reason {
        case .offline: "\(what): your server can't be reached."
        case .server(let why): "\(what). \(sentence(why))"
        case .mailbox(let why):
            said(why).map { "\(what). The mailbox said: \($0)" } ?? "\(what): the mailbox refused."
        case .changed(let words): words
        }
    }

    /// The mailbox's own words, when it gave any.
    private static func said(_ why: String?) -> String? {
        let words = HomeWords.oneLine(why ?? "")
        return words.isEmpty ? nil : sentence(words)
    }

    /// As much of someone's name, and of a reason, as the strip has room for.
    static let longestName = 20
    static let longestReason = 110

    private static func sentence(_ words: String) -> String {
        let line = cut(HomeWords.oneLine(words), at: longestReason)
        return line.last.map { ".!?…".contains($0) } == true ? line : line + "."
    }

    static func cut(_ words: String, at longest: Int) -> String {
        words.count > longest ? words.prefix(longest - 1).trimmingCharacters(in: .whitespaces) + "…" : words
    }

    fileprivate static func time(_ at: Date, ifNoReply: Bool?) -> String {
        let time = at.formatted(.dateTime.weekday(.wide).hour().minute())
        return "until \(time)\(ifNoReply == true ? ", unless someone answers" : "")"
    }
}

/// An action on several mails, or one that didn't happen, as the parts of a sentence: "marked", "14 mails", "as read".
private struct Deed {
    let past: String
    let plain: String
    /// After the mails: of one, and of more.
    var tail: (one: String, more: String) = ("", "")
    /// It is about who sent them.
    var isOfSenders = false

    init(_ past: String, _ plain: String, _ tail: String = "", more: String? = nil, ofSenders: Bool = false) {
        self.past = past
        self.plain = plain
        self.tail = (tail, more ?? tail)
        isOfSenders = ofSenders
    }

    init(_ action: ActionInput) {
        self =
            switch action {
            case .done: Deed("Archived", "archive")
            case .read: Deed("Marked", "mark", "as read")
            case .unread: Deed("Marked", "mark", "as unread")
            case .stack(.replyLater): Deed("Moved", "move", "to To reply")
            case .stack(.setAside): Deed("Pinned", "pin")
            case .unstack: Deed("Took", "take", "off its list", more: "off their list")
            case .comeBack(let at, let ifNoReply):
                Deed("Snoozed", "snooze", ActionWords.time(at, ifNoReply: ifNoReply))
            case .cancelComeBack: Deed("Unsnoozed", "unsnooze")
            case .categorize(.newsletter): Deed("Moved", "move", "to the feed")
            case .categorize(.invoice):
                Deed("Moved", "move", "to the paper trail as an invoice", more: "to the paper trail as invoices")
            case .categorize(.receipt):
                Deed("Moved", "move", "to the paper trail as a receipt", more: "to the paper trail as receipts")
            case .categorize(.conversation): Deed("Moved", "move", "to Home")
            case .categorize(.notification): Deed("Moved", "move", "to Updates")
            case .task: Deed("Added", "add", "to Tasks")
            case .notTask: Deed("Took", "take", "off Tasks")
            case .noAnswer: Deed("Marked", "mark", "as needing no reply")
            case .trash: Deed("Moved", "move", "to Trash")
            case .allowSender: Deed("Let in", "let in", ofSenders: true)
            case .blockSender: Deed("Blocked", "block", ofSenders: true)
            default: Deed("Changed", "change")
            }
    }

    /// "Marked 14 mails from GitHub as read". `the`: one of them is "the mail" rather than "one mail".
    func words(_ verb: KeyPath<Deed, String>, count: Int, from sender: String?, the: Bool = false) -> String {
        let thing = isOfSenders ? "sender" : "mail"
        let what = count == 1 ? "\(the ? "the" : "one") \(thing)" : "\(count) \(thing)s"
        let who = sender.map { " from \(ActionWords.cut(HomeWords.oneLine($0), at: ActionWords.longestName))" } ?? ""
        let tail = count == 1 ? tail.one : tail.more
        return "\(self[keyPath: verb]) \(what)\(who)\(tail.isEmpty ? "" : " \(tail)")"
    }
}

/// What came of taking an action back.
enum UndoneWords {
    /// As much of a subject as fits in the strip on the narrowest card.
    static let longest = 48

    static func line(_ step: UndoneStep) -> String {
        let mails = step.count == 1 ? "one mail" : "\(step.count) mails"
        let what =
            step.subject.map(cut)
            ?? mails + (step.sender.map { " from \(ActionWords.cut(HomeWords.oneLine($0), at: 20))" } ?? "")
        return switch step.outcome {
        case .undone where step.left > 0: "Undone: \(what). \(step.left) had changed since."
        case .undone: "Undone: \(what)"
        case .tooLate: "Too late to undo: \(what)"
        case .failed: "Couldn't undo: \(what)"
        }
    }

    private static func cut(_ subject: String) -> String {
        let line = subject.split(whereSeparator: \.isNewline).joined(separator: " ")
        return line.isEmpty ? "(no subject)" : ActionWords.cut(line, at: longest)
    }
}
