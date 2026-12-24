import Foundation
import Testing
import UsualMailKit

@testable import UsualMailUI

/// The keys' panels (`KeyDesk`), and the G that waits for its letter.
@MainActor
struct KeyDeskTests {
    private static let sample = SampleData.bundled
    private static let calendar: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .gmt
        return calendar
    }()

    private func mail(_ id: String) -> MailThread {
        Self.sample.threads.first { $0.id == id }!
    }

    private func snoozing(_ id: String = "thr_1") -> KeyDesk.Snoozing {
        .init(PickedMails([mail(id)]), on: .open(id), now: Self.sample.now, calendar: Self.calendar)
    }

    private func press(_ key: PressedKey.Key, repeats: Bool = false) -> PressedKey {
        PressedKey(key: key, repeats: repeats)
    }

    // MARK: Snooze until

    @Test func itAsksTheTimesOfTheBarsMenu() {
        let times = SnoozeChoice.choices(now: Self.sample.now, calendar: Self.calendar)
        #expect(times.count == 5)
        #expect(snoozing().choices.map(\.title) == times.map(\.title))
        #expect(snoozing().choices.map(\.input) == times.map(\.input))
        // A mail that waits already can come back now, last.
        let waiting = snoozing("thr_9")
        #expect(waiting.choices.map(\.title) == times.map(\.title) + ["Unsnooze"])
        #expect(waiting.choices.last?.input == .cancelComeBack)
        #expect(waiting.choices.count <= 9, "each has a digit")
    }

    @Test func jAndKGoThroughTheTimesAndReturnTakesOne() {
        let desk = KeyDesk()
        desk.panel = .snooze(snoozing())
        func chosen() -> Int? {
            if case .snooze(let snoozing)? = desk.panel { snoozing.chosen } else { nil }
        }
        #expect(desk.answer(press(.up)) == .nothing)
        #expect(chosen() == 0, "the first is chosen, and nothing is above it")
        #expect(desk.answer(press(.types("j"))) == .nothing && desk.answer(press(.down)) == .nothing)
        #expect(chosen() == 2)
        #expect(desk.answer(press(.types("k"))) == .nothing)
        #expect(chosen() == 1)
        #expect(desk.answer(press(.return)) == .choose(snoozing().choices[1]))
        for _ in 0..<9 { _ = desk.answer(press(.down, repeats: true)) }
        #expect(chosen() == 4, "held, it stops at the last")
    }

    @Test func aDigitTakesItsTimeAndNothingElseDoes() {
        let desk = KeyDesk()
        desk.panel = .snooze(snoozing())
        let choices = snoozing().choices
        for (index, choice) in choices.enumerated() {
            #expect(desk.answer(press(.types(Character("\(index + 1)")))) == .choose(choice))
        }
        for key in ["0", "6", "9", "e", "z", "?", "½"] as [Character] {
            #expect(desk.answer(press(.types(key))) == .nothing, "\(key)")
        }
        // The key that opened the panel, still held down, chooses nothing in it.
        for key in [PressedKey.Key.types("1"), .return, .types("b")] {
            #expect(desk.answer(press(key, repeats: true)) == .nothing)
        }
        #expect(desk.panel == .snooze(snoozing()))
    }

    @Test func bAndEscCloseIt() {
        let desk = KeyDesk()
        desk.panel = .snooze(snoozing())
        #expect(desk.answer(press(.types("b"))) == .close)
        #expect(desk.answer(press(.escape)) == .close)
    }

    // MARK: The list of the keys

    @Test func theListClosesByTheKeyThatOpenedItOrAnyThatSaysDone() {
        let desk = KeyDesk()
        desk.panel = .keys
        for key in [PressedKey.Key.escape, .return, .space, .types("?")] {
            #expect(desk.answer(press(key)) == .close)
        }
        #expect(desk.answer(press(.types("?"), repeats: true)) == .nothing, "still held down")
        for key in [PressedKey.Key.types("e"), .types("j"), .down, .pageDown, .types("1")] {
            #expect(desk.answer(press(key)) == .nothing)
        }
        #expect(desk.panel == .keys)
    }

    // MARK: G

    @Test func gWaitsAMomentForOneLetter() {
        let desk = KeyDesk()
        let now = Date()
        #expect(!desk.takeGoing(at: now))
        desk.startGoing(at: now)
        #expect(desk.takeGoing(at: now + 1.4))
        #expect(!desk.takeGoing(at: now + 1.4), "for one letter only")
        desk.startGoing(at: now)
        #expect(!desk.takeGoing(at: now + 1.6), "pressed long ago, it is forgotten")
    }
}
