import SwiftUI
import UsualMailKit

/// What the keys have under way in one window: a panel over it, or a G that waits for its letter.
@MainActor
@Observable
final class KeyDesk {
    enum Panel: Equatable {
        /// The list of the keys.
        case keys
        case snooze(Snoozing)
    }

    /// What a letter acts on: the open mail, the chosen row, or the picked ones.
    enum Target: Equatable {
        case open(String)
        case row(ListCursor.Row)
        case picks
    }

    /// "Snooze until": the times, each with its number, and which one Return takes.
    struct Snoozing: Equatable {
        struct Choice: Equatable, Identifiable {
            let title: String
            let input: ActionInput
            var id: String { title }
        }

        let target: Target
        let choices: [Choice]
        var chosen = 0

        /// The times the bar's menu has at `now`; for mail that waits already, bringing it back too.
        init(_ mails: PickedMails, on target: Target, now: Date, calendar: Calendar = .current) {
            self.target = target
            let times = SnoozeChoice.choices(now: now, calendar: calendar).map {
                Choice(title: $0.title, input: $0.input)
            }
            let button = mails.button(for: .snooze, now: now)
            choices = times + (button.input.map { [Choice(title: button.title, input: $0)] } ?? [])
        }
    }

    var panel: Panel?
    @ObservationIgnored private var wentAt: Date?

    /// How long G waits for its letter.
    static let going: TimeInterval = 1.5

    func startGoing(at now: Date = Date()) {
        wentAt = now
    }

    /// Whether the key pressed now says where a G goes; whatever it is, the G is done with.
    func takeGoing(at now: Date = Date()) -> Bool {
        defer { wentAt = nil }
        return wentAt.map { now.timeIntervalSince($0) <= Self.going } ?? false
    }

    /// What a key does to the open panel. Every key is the panel's while it is open.
    enum Answer: Equatable {
        case nothing
        case close
        case choose(Snoozing.Choice)
    }

    func answer(_ press: PressedKey) -> Answer {
        if press.key == .escape { return .close }
        guard case .snooze(var snoozing) = panel else {
            return [.return, .space, .types("?")].contains(press.key) && !press.repeats ? .close : .nothing
        }
        let last = snoozing.choices.count - 1
        switch press.key {
        case .down, .types("j"): snoozing.chosen = min(snoozing.chosen + 1, last)
        case .up, .types("k"): snoozing.chosen = max(snoozing.chosen - 1, 0)
        case .return where !press.repeats: return .choose(snoozing.choices[snoozing.chosen])
        case .types("b") where !press.repeats: return .close
        case .types(let character):
            guard !press.repeats, let number = character.wholeNumberValue, snoozing.choices.indices.contains(number - 1)
            else { return .nothing }
            return .choose(snoozing.choices[number - 1])
        default: return .nothing
        }
        panel = .snooze(snoozing)
        return .nothing
    }
}
