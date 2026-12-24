import SwiftUI

/// What a key asks for in the Mac's mail window. The letters are Gmail's, which many hands know
/// (https://support.google.com/mail/answer/6594), where the app does the same thing: the research of 2026-12-23 found
/// people choosing their mail app by them ("Gmail style keyboard shortcuts for triage"). The app's own are T for To reply
/// and, in Screening, Y and N.
enum MailKey: Hashable, Sendable {
    case next, previous, open, back
    /// The arrows: from row to row in a list, a few lines where there is something to read.
    case down, up
    /// Esc: out of the open mail, or the choice put away.
    case escape
    case scroll(KeyScroll)
    case archive, snooze, pin, replyLater, trash, read, unread, task
    /// Picking the chosen row, or letting it go; the next one with it, with ⇧ and an arrow; and every row, with ⌘A.
    case pick, stretch(Int), pickAll
    case undo
    case letIn, block
    case answer(Answer)
    case write
    case search
    /// The list of the keys.
    case help
    /// G, which waits for the letter that says where.
    case go
    case place(Place)
}

/// How a key moves what is on the card: a page, a few lines, or to either end.
enum KeyScroll: Hashable, Sendable {
    case page(down: Bool)
    case lines(down: Bool)
    case end(down: Bool)
}

/// A key as it was pressed.
struct PressedKey: Hashable, Sendable {
    enum Key: Hashable, Sendable {
        /// What it types, a letter in lower case.
        case types(Character)
        case up, down, `return`, escape, space, pageUp, pageDown, home, end
        /// ⌘A.
        case all
    }

    var key: Key
    var shift = false
    /// Held down.
    var repeats = false
}

extension MailKey {
    /// `letters`: whether letters and signs are on (`KeySettings`); without them the keys that type nothing remain.
    /// `going`: G was just pressed.
    init?(_ press: PressedKey, letters: Bool = true, going: Bool = false) {
        switch press.key {
        case .types(let character):
            guard letters else { return nil }
            if going {
                guard let place = Self.places[character], !press.shift else { return nil }
                self = .place(place)
            } else if let sign = Self.signs[character] {
                self = sign
            } else {
                guard let key = (press.shift ? Self.withShift : Self.alone)[character] else { return nil }
                self = key
            }
        case .down: self = press.shift ? .stretch(1) : .down
        case .up: self = press.shift ? .stretch(-1) : .up
        case .all: self = .pickAll
        case .return: self = .open
        case .escape: self = .escape
        case .space: self = .scroll(.page(down: !press.shift))
        case .pageDown: self = .scroll(.page(down: true))
        case .pageUp: self = .scroll(.page(down: false))
        case .home: self = .scroll(.end(down: false))
        case .end: self = .scroll(.end(down: true))
        }
    }

    private static let alone: [Character: MailKey] = [
        "j": .next, "k": .previous, "o": .open, "u": .back,
        "e": .archive, "b": .snooze, "s": .pin, "t": .replyLater, "z": .undo,
        "x": .pick, "y": .letIn, "n": .block,
        "r": .answer(.reply), "a": .answer(.replyAll), "f": .answer(.forward), "c": .write,
        "g": .go,
    ]

    private static let withShift: [Character: MailKey] = ["i": .read, "u": .unread, "t": .task]

    /// Matched by what is typed, wherever the keyboard has them.
    private static let signs: [Character: MailKey] = ["#": .trash, "/": .search, "?": .help]
    static let signCharacters = Set(signs.keys)

    static let places: [Character: Place] = [
        "h": .tab(.home), "k": .tab(.tasks), "u": .tab(.notifications), "f": .tab(.reads), "r": .tab(.receipts),
        "t": .toReply, "s": .pinned, "b": .snoozed, "d": .drafts, "i": .inbox, "n": .screening,
    ]

    /// Whether holding it down goes on: moving does, and nothing that changes a mail.
    var goesOn: Bool {
        switch self {
        case .next, .previous, .down, .up, .stretch, .scroll: true
        default: false
        }
    }
}

/// The letters switch, in Settings' Appearance tab: people who speak to their Mac press single letters without meaning to
/// (WCAG 2.1.4, "Character Key Shortcuts"), as does anyone who thinks a field has the focus.
enum KeySettings {
    static let letters = "UsualMailLetterKeys"
}
