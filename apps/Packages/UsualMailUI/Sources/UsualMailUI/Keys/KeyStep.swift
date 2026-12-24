import Foundation
import UsualMailKit

/// What a key finds in the window: where it is, and the mail a letter is about.
struct KeyPlace {
    /// A mail is open in the card.
    var reading = false
    /// A sender's page is on show, over what it was opened from.
    var covering = false
    /// Search's results are on show, which have keys of their own.
    var searching = false
    /// The list has rows to go through.
    var hasRows = false
    /// One of them is chosen, a draft's too.
    var hasRow = false
    /// Its rows can be picked.
    var canPick = false
    /// The open mail, or the chosen row's; none for a draft's.
    var mail: MailThread?
    /// The mails picked, which the letters that sort are then about.
    var picked: PickedMails?
    /// Whether any of what a letter sorts reads as unread, and whether any reads as read: a group's row is unread when
    /// any of its mails is.
    var unread = false
    var read = false
    /// Who owes the answer, on rows of To reply's own lists.
    var owedBy: AnswerOwedBy?
    /// What answering the mail offers (`MailStore.answers`).
    var answers: [Answer] = []
    /// What Tasks offers for what a letter sorts (`TaskRules.menuChoice`).
    var task: TaskRules.Choice?
    /// The server has Tasks.
    var tasks = false
    /// Mail can be written here; the profile a new one is from.
    var writes = false
    var profile: String?
    var now = Date()

    /// What a letter that sorts is about: the picked mails, else the open one or the chosen row's.
    var sorted: PickedMails { picked ?? PickedMails(mail.map { [$0] } ?? []) }
}

/// What the window does for a key. The letters do what the open mail's buttons and a row's menu do, and nothing where
/// those don't offer it: then the key is nobody's, and the Mac beeps.
enum KeyStep: Hashable {
    case move(Int)
    case open
    case back
    /// Puts the chosen row's mark away.
    case hide
    /// Picks the chosen row, or lets it go; the rows on from it; every row.
    case pick, stretch(Int), pickAll
    /// Lets what is picked go.
    case unpick
    case scroll(KeyScroll)
    case act(ActionInput)
    /// Asks when the mail should come back.
    case snooze
    case compose(ComposeTarget)
    case undo
    case search
    case help
    case go(Place)

    init?(_ key: MailKey, at here: KeyPlace) {
        if here.searching, !Self.heardAnywhere(key) { return nil }
        let step: KeyStep? =
            switch key {
            case .next: .move(1)
            case .previous: .move(-1)
            case .down: here.reading || !here.hasRows ? .scroll(.lines(down: true)) : .move(1)
            case .up: here.reading || !here.hasRows ? .scroll(.lines(down: false)) : .move(-1)
            case .open: here.hasRow && !here.reading ? .open : nil
            case .back: here.reading || here.covering ? .back : nil
            // The open mail's own back button takes it.
            case .escape: here.picked != nil ? .unpick : here.hasRow && !here.reading ? .hide : nil
            case .pick: here.canPick && here.mail != nil ? .pick : nil
            case .stretch(let by): here.canPick ? .stretch(by) : nil
            case .pickAll: here.canPick ? .pickAll : nil
            case .scroll(let how): .scroll(how)
            case .undo: .undo
            case .search: .search
            case .help: .help
            case .go: nil
            case .place(let place): here.tasks || place != .tab(.tasks) ? .go(place) : nil
            case .write: here.writes ? .compose(.new(inboxId: here.profile)) : nil
            case .answer(let answer): Self.answering(answer, at: here)
            case .letIn: here.sorted.isScreened ? .act(.allowSender) : nil
            case .block: here.sorted.isScreened ? .act(.blockSender) : nil
            case .archive, .snooze, .pin, .replyLater, .trash, .read, .unread, .task: Self.sorting(key, at: here)
            }
        guard let step else { return nil }
        self = step
    }

    /// What is about no row and no open mail.
    private static func heardAnywhere(_ key: MailKey) -> Bool {
        switch key {
        case .undo, .write, .search, .help, .go, .place: true
        default: false
        }
    }

    /// Nothing for a mail in Screening, whose sender is let in or blocked first.
    private static func sorting(_ key: MailKey, at here: KeyPlace) -> KeyStep? {
        let sorted = here.sorted
        guard !sorted.mails.isEmpty, !sorted.mails.contains(where: \.screened) else { return nil }
        let archived = sorted.mails.allSatisfy(\.done)
        switch key {
        case .archive:
            // On a mail that is archived already, or was read long ago and waits for the others, it is the row's own
            // check.
            if here.owedBy == .them || (archived && sorted.mails.allSatisfy { $0.answerOwedBy != nil }) {
                return .act(.noAnswer)
            }
            return archived ? nil : .act(.done)
        case .snooze: return .snooze
        case .pin: return sorted.button(for: .pin, now: here.now).input.map { .act($0) }
        case .replyLater: return sorted.button(for: .replyLater, now: here.now).input.map { .act($0) }
        case .trash: return .act(.trash)
        case .read: return here.unread ? .act(.read) : nil
        case .unread: return here.read ? .act(.unread) : nil
        case .task:
            return switch here.task {
            case .add: .act(.task())
            case .notTask: .act(.notTask)
            case nil: nil
            }
        default: return nil
        }
    }

    /// Reply all answers everyone the mail reaches, its sender alone when that is all; the composer works it out.
    private static func answering(_ answer: Answer, at here: KeyPlace) -> KeyStep? {
        guard let mail = here.mail, here.answers.contains(answer == .replyAll ? .reply : answer) else { return nil }
        if answer == .reply, here.owedBy == .them { return .compose(.nudge(threadId: mail.id)) }
        return .compose(answer.target(threadID: mail.id))
    }
}
