import SwiftUI
import Testing

@testable import UsualMailKit
@testable import UsualMailUI

/// The keys' panels laid out (`KeysPanel`), and the words of what an undo took back (`UndoneWords`).
@MainActor
struct KeysPanelTests {
    private static let sample = SampleData.bundled

    #if os(macOS)
        /// How large the panel is, on a window that gives it all the room it asks for.
        private func size(_ panel: KeyDesk.Panel, tasks: Bool = true, writes: Bool = true) -> CGSize {
            let desk = KeyDesk()
            desk.panel = panel
            let view = KeysPanel(desk: desk, tasks: tasks, writes: writes) { _ in }
            return NSHostingView(rootView: view.fixedSize()).fittingSize
        }

        @Test func theListOfTheKeysFitsTheSmallestWindow() {
            let size = size(.keys)
            #expect(size.width > 400 && size.height > 200, "\(size)")
            #expect(size.width <= 820 - 2 * 24 && size.height <= 560 - 2 * 24, "\(size)")
        }

        @Test func theTimesFitItToo() throws {
            let mail = try #require(Self.sample.threads.first { $0.id == "thr_9" })
            let size = size(.snooze(.init(PickedMails([mail]), on: .open(mail.id), now: Self.sample.now)))
            #expect(size.width >= SnoozeMenu.minWidth && size.width <= 500 && size.height <= 300, "\(size)")
        }
    #endif

    // MARK: What an undo took back

    private func step(_ outcome: UndoneStep.Outcome, _ threads: [String] = ["thr_1"], subject: String? = nil)
        -> UndoneStep
    {
        UndoneStep(outcome: outcome, threadIDs: threads, subject: subject)
    }

    @Test func theStripSaysWhatItWas() {
        #expect(UndoneWords.line(step(.undone, subject: "Lease renewal")) == "Undone: Lease renewal")
        #expect(UndoneWords.line(step(.tooLate, subject: "Lease renewal")) == "Too late to undo: Lease renewal")
        #expect(UndoneWords.line(step(.failed, subject: "Lease renewal")) == "Couldn't undo: Lease renewal")
        #expect(UndoneWords.line(step(.undone, ["a", "b", "c"])) == "Undone: 3 mails")
        #expect(UndoneWords.line(step(.undone)) == "Undone: one mail", "no longer in the copy")
        #expect(UndoneWords.line(step(.undone, subject: "")) == "Undone: (no subject)")
    }

    @Test func aLongSubjectIsCutToTheStrip() {
        let long = String(repeating: "word ", count: 30)
        let line = UndoneWords.line(step(.undone, subject: long))
        #expect(line.count == "Undone: ".count + UndoneWords.longest && line.hasSuffix("…"))
        let whole = String(repeating: "w", count: UndoneWords.longest)
        #expect(UndoneWords.line(step(.undone, subject: whole)) == "Undone: \(whole)")
        #expect(UndoneWords.line(step(.undone, subject: "Two\r\nlines")) == "Undone: Two lines")
    }
}
