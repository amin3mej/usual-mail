/// The words of the list of the keys ("?"), and the letter a control's tooltip names.
enum KeyWords {
    struct Line: Hashable {
        /// The keys, each on its own cap.
        let keys: [String]
        /// Other keys that do the same.
        var or: [String] = []
        /// One after the other, not together.
        var inTurn = false
        let words: String
    }

    struct Group: Hashable {
        let title: String
        let lines: [Line]
    }

    /// In the panel's three columns. What a server without Tasks, or one that can't send, doesn't have is left out.
    static func columns(tasks: Bool, writes: Bool) -> [[Group]] {
        let moving = [
            Line(keys: ["J"], or: ["↓"], words: "Next mail"),
            Line(keys: ["K"], or: ["↑"], words: "The one before"),
            Line(keys: ["O"], or: ["↩"], words: "Open"),
            Line(keys: ["U"], or: ["esc"], words: "Back to the list"),
            Line(keys: ["space"], words: "A page down, ⇧ up"),
            Line(keys: ["/"], or: ["⌘", "K"], words: "Search"),
            Line(keys: ["?"], words: "These keys"),
        ]
        let writing = [
            Line(keys: ["R"], words: "Reply"),
            Line(keys: ["A"], words: "Reply all"),
            Line(keys: ["F"], words: "Forward"),
            Line(keys: ["C"], words: "New mail"),
        ]
        let selecting = [
            Line(keys: ["X"], words: "Select, or not"),
            Line(keys: ["⇧", "↓"], words: "The next ones too"),
            Line(keys: ["⌘", "A"], words: "Every mail"),
        ]
        let sorting = [
            Line(keys: ["E"], words: "Archive"),
            Line(keys: ["B"], words: "Snooze"),
            Line(keys: ["S"], words: "Pin, or unpin"),
            Line(keys: ["T"], words: "Reply later, or not"),
            tasks ? Line(keys: ["⇧", "T"], words: "A task, or not") : nil,
            Line(keys: ["⇧", "I"], words: "Mark as read"),
            Line(keys: ["⇧", "U"], words: "Mark as unread"),
            Line(keys: ["#"], words: "Move to Trash"),
            Line(keys: ["Z"], words: "Undo, step by step"),
        ].compactMap { $0 }
        let screening = [Line(keys: ["Y"], words: "Let in"), Line(keys: ["N"], words: "Block")]
        let order: [Place] = [
            .tab(.home), .tab(.tasks), .tab(.notifications), .tab(.reads), .tab(.receipts), .screening, .toReply,
            .pinned, .snoozed, .drafts, .inbox,
        ]
        let going = order.filter { tasks || $0 != .tab(.tasks) }.compactMap { place in
            MailKey.places.first { $0.value == place }.map {
                Line(keys: ["G", $0.key.uppercased()], inTurn: true, words: place.title)
            }
        }
        return [
            [Group(title: "Moving", lines: moving)] + (writes ? [Group(title: "Writing", lines: writing)] : []),
            [
                Group(title: "Selecting", lines: selecting), Group(title: "Sorting", lines: sorting),
                Group(title: "In Screening", lines: screening),
            ],
            [Group(title: "Going to", lines: going)],
        ]
    }

    /// A tooltip's words: "Archive (E)" while the letters are on, else with the menus' own shortcut, if it has one.
    static func hint(_ title: String, _ letter: String?, menu: String? = nil, letters: Bool) -> String {
        guard let key = letters ? letter ?? menu : menu else { return title }
        return "\(title) (\(key))"
    }
}

extension BarAction {
    /// The letter that does what the button does now; none for a button whose way back no letter takes.
    func letter(chosen: Bool) -> String? {
        switch self {
        case .reply: "R"
        case .replyLater: "T"
        case .pin: "S"
        case .snooze: chosen ? nil : "B"
        case .archive: chosen ? nil : "E"
        case .letIn: "Y"
        case .block: "N"
        case .read: "⇧I"
        case .trash: "#"
        case .more: nil
        }
    }
}
