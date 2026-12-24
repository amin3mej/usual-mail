import Testing

@testable import UsualMailUI

/// Which key asks for what (`MailKey`), and that the list of the keys says so.
struct MailKeyTests {
    private func key(_ character: Character, shift: Bool = false, letters: Bool = true, going: Bool = false) -> MailKey?
    {
        MailKey(PressedKey(key: .types(character), shift: shift), letters: letters, going: going)
    }

    @Test func theLettersAreGmails() {
        let expected: [Character: MailKey] = [
            "j": .next, "k": .previous, "o": .open, "u": .back, "e": .archive, "b": .snooze, "s": .pin,
            "z": .undo, "r": .answer(.reply), "a": .answer(.replyAll), "f": .answer(.forward), "c": .write, "g": .go,
            "#": .trash, "/": .search, "?": .help,
            // The app's own.
            "t": .replyLater, "x": .pick, "y": .letIn, "n": .block,
        ]
        for character in "abcdefghijklmnopqrstuvwxyz0123456789#/?.,;-=[]" {
            #expect(key(character) == expected[character], "\(character)")
        }
    }

    @Test func shiftTurnsThreeLettersIntoOthersAndTheRestIntoNothing() {
        let expected: [Character: MailKey] = ["i": .read, "u": .unread, "t": .task]
        for character in "abcdefghijklmnopqrstuvwxyz" {
            #expect(key(character, shift: true) == expected[character], "\(character)")
        }
        // Typed with Shift on most keyboards, without it on others.
        #expect(key("?", shift: true) == .help)
        #expect(key("#", shift: true) == .trash)
    }

    @Test func afterGALetterIsAPlaceAndNothingElse() {
        #expect(key("h", going: true) == .place(.tab(.home)))
        #expect(key("k", going: true) == .place(.tab(.tasks)))
        #expect(key("s", going: true) == .place(.pinned))
        // Never what it does alone.
        #expect(key("e", going: true) == nil)
        #expect(key("#", going: true) == nil)
        #expect(key("h", shift: true, going: true) == nil)
    }

    @Test func withTheLettersOffOnlyTheKeysThatTypeNothingWork() {
        for character in "jkeuz#/?" { #expect(key(character, letters: false) == nil, "\(character)") }
        let kept: [(PressedKey.Key, MailKey)] = [
            (.up, .up), (.down, .down), (.return, .open), (.escape, .escape), (.space, .scroll(.page(down: true))),
            (.pageUp, .scroll(.page(down: false))), (.pageDown, .scroll(.page(down: true))),
            (.home, .scroll(.end(down: false))), (.end, .scroll(.end(down: true))),
        ]
        for (pressed, expected) in kept {
            #expect(MailKey(PressedKey(key: pressed), letters: false) == expected)
            #expect(MailKey(PressedKey(key: pressed)) == expected)
        }
        #expect(MailKey(PressedKey(key: .space, shift: true)) == .scroll(.page(down: false)))
    }

    @Test func shiftWithAnArrowPicksOnAndCommandAPicksEverything() {
        for letters in [true, false] {
            #expect(MailKey(PressedKey(key: .down, shift: true), letters: letters) == .stretch(1))
            #expect(MailKey(PressedKey(key: .up, shift: true), letters: letters) == .stretch(-1))
            #expect(MailKey(PressedKey(key: .all), letters: letters) == .pickAll)
        }
        // Whatever G waits for.
        #expect(MailKey(PressedKey(key: .all), going: true) == .pickAll)
    }

    @Test func onlyMovingGoesOnWhileAKeyIsHeld() {
        let moving: [MailKey] = [.next, .previous, .up, .down, .stretch(1), .scroll(.page(down: true))]
        let once: [MailKey] = [
            .open, .back, .escape, .archive, .snooze, .pin, .replyLater, .trash, .read, .unread, .task, .undo, .letIn,
            .block, .answer(.reply), .write, .search, .help, .go, .place(.pinned), .pick, .pickAll,
        ]
        for key in moving { #expect(key.goesOn, "\(key)") }
        for key in once { #expect(!key.goesOn, "\(key)") }
    }

    // MARK: The list

    private func lines(tasks: Bool = true, writes: Bool = true) -> [KeyWords.Line] {
        KeyWords.columns(tasks: tasks, writes: writes).flatMap { $0 }.flatMap(\.lines)
    }

    /// What the caps of a line are, pressed.
    private func pressed(_ caps: [String]) -> MailKey? {
        let named: [String: PressedKey.Key] = ["↓": .down, "↑": .up, "↩": .return, "esc": .escape, "space": .space]
        if let one = caps.first, caps.count == 1 {
            return MailKey(PressedKey(key: named[one] ?? .types(Character(one.lowercased()))))
        }
        guard caps.count == 2, let last = caps[1].lowercased().first else { return nil }
        if let arrow = named[caps[1]] { return MailKey(PressedKey(key: arrow, shift: caps[0] == "⇧")) }
        if caps == ["⌘", "A"] { return MailKey(PressedKey(key: .all)) }
        return key(last, shift: caps[0] == "⇧", going: caps[0] == "G")
    }

    @Test func everyLineOfTheListIsAKeyThatDoesThat() {
        let expected: [String: MailKey] = [
            "Next mail": .next, "The one before": .previous, "Open": .open, "Back to the list": .back,
            "A page down, ⇧ up": .scroll(.page(down: true)), "Search": .search, "These keys": .help,
            "Reply": .answer(.reply), "Reply all": .answer(.replyAll), "Forward": .answer(.forward),
            "New mail": .write, "Archive": .archive, "Snooze": .snooze, "Pin, or unpin": .pin,
            "Reply later, or not": .replyLater, "A task, or not": .task, "Mark as read": .read,
            "Mark as unread": .unread, "Move to Trash": .trash, "Undo, step by step": .undo, "Let in": .letIn,
            "Block": .block, "Select, or not": .pick, "The next ones too": .stretch(1), "Every mail": .pickAll,
        ]
        for line in lines() {
            let does = pressed(line.keys)
            if line.inTurn {
                let place = MailKey.places.values.first { $0.title == line.words }
                #expect(does == place.map(MailKey.place), "\(line.words)")
            } else {
                #expect(does == expected[line.words] && does != nil, "\(line.words)")
            }
        }
        // The other keys of a line do the same, where they are pressed: an arrow moves in a list, Esc leaves a mail.
        let others = Dictionary(uniqueKeysWithValues: lines().filter { !$0.or.isEmpty }.map { ($0.words, $0.or) })
        #expect(others.count == 5)
        #expect(others["Next mail"].flatMap(pressed) == .down)
        #expect(others["The one before"].flatMap(pressed) == .up)
        #expect(others["Open"].flatMap(pressed) == .open)
        #expect(others["Back to the list"].flatMap(pressed) == .escape)
        #expect(others["Search"] == ["⌘", "K"])
    }

    @Test func everyLetterIsOnTheList() {
        let caps = Set(lines().map(\.keys))
        for character in "abcdefghijklmnopqrstuvwxyz#/?" {
            let cap = character.uppercased()
            // G is on it with each letter it waits for.
            if key(character) != nil, character != "g" { #expect(caps.contains([cap]), "\(character)") }
            if character.isLetter, key(character, shift: true) != nil { #expect(caps.contains(["⇧", cap]), "⇧\(cap)") }
            if key(character, going: true) != nil { #expect(caps.contains(["G", cap]), "G \(cap)") }
        }
    }

    @Test func theListLeavesOutWhatTheServerDoesNotHave() {
        let words = Set(lines(tasks: false).map(\.words))
        #expect(!words.contains("Tasks") && !words.contains("A task, or not"))
        #expect(words.contains("Updates") && words.contains("Reply"))
        let quiet = Set(lines(writes: false).map(\.words))
        #expect(quiet.isDisjoint(with: ["Reply", "Reply all", "Forward", "New mail"]))
    }

    // MARK: Tooltips

    @Test func aTooltipNamesTheLetterWhileTheLettersAreOn() {
        #expect(KeyWords.hint("Archive", "E", letters: true) == "Archive (E)")
        #expect(KeyWords.hint("Archive", "E", letters: false) == "Archive")
        #expect(KeyWords.hint("Reply", "R", menu: "⌘R", letters: true) == "Reply (R)")
        #expect(KeyWords.hint("Reply", "R", menu: "⌘R", letters: false) == "Reply (⌘R)")
        #expect(KeyWords.hint("More", nil, letters: true) == "More")
    }

    @Test func theLetterOfAButtonIsTheKeyThatDoesItsWork() {
        let expected: [BarAction: MailKey] = [
            .reply: .answer(.reply), .replyLater: .replyLater, .pin: .pin, .snooze: .snooze, .archive: .archive,
            .letIn: .letIn, .block: .block, .read: .read, .trash: .trash,
        ]
        for action in BarAction.allCases {
            let letter = action.letter(chosen: false)
            let does = letter.flatMap { caps in
                caps.last.flatMap { key(Character($0.lowercased()), shift: caps.first == "⇧") }
            }
            #expect(does == expected[action], "\(action)")
        }
        // The way back by the same letter, where it is one.
        #expect(BarAction.pin.letter(chosen: true) == "S")
        #expect(BarAction.replyLater.letter(chosen: true) == "T")
        #expect(BarAction.archive.letter(chosen: true) == nil)
        #expect(BarAction.snooze.letter(chosen: true) == nil)
    }
}
