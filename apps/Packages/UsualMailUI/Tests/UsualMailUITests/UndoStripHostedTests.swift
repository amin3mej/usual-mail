import AppKit
import SwiftUI
import Testing

@testable import UsualMailKit
@testable import UsualMailUI

/// When the undo strip shows and gives way (`UndoStrip`), in a window: it has a height only while it says something.
@MainActor
@Suite(.serialized)
struct UndoStripHostedTests {
    /// With the app's fonts: words measured before they are there keep the wrong size, for the tests after them too.
    private func strip(_ store: MailStore) -> ClickedWindow {
        #expect(Theme.registerFonts().isEmpty)
        return ClickedWindow(UndoStrip().environment(store), width: 500, height: 100)
    }

    private func height(_ window: ClickedWindow) -> CGFloat {
        window.host.layoutSubtreeIfNeeded()
        return window.host.fittingSize.height
    }

    private func shows(_ window: ClickedWindow) -> Bool { height(window) > 20 }

    /// Until 0.4.0 the second one's strip was put away at once: waiting for the first to have shown long enough, cut
    /// short, put away whatever showed.
    @Test func aSecondActionSoonAfterHasItsOwnTime() async throws {
        let store = try await MailStore.sample(.bundled, keepsActions: true)
        let window = strip(store)
        defer { window.close() }
        #expect(!shows(window))
        await store.perform(.done, on: ["thr_1"])
        try await waitUntil("the first shows") { self.shows(window) }
        await store.perform(.done, on: ["thr_2"])
        try #require(store.lastAction?.records.map(\.threadId) == ["thr_2"])
        try await Task.sleep(for: .milliseconds(600))
        #expect(shows(window))
    }

    @Test func aRefusalIsSaidButNotInTheVisitorsSample() async throws {
        let ask = RefusedAsk(id: 1, action: .done, count: 14, reason: .offline)
        let store = try await heldStore()
        let window = strip(store)
        defer { window.close() }
        store.refusedAsk = ask
        try await waitUntil("it is said") { self.shows(window) }
        // The next one, whatever became of the last.
        store.refusedAsk = RefusedAsk(id: 2, action: .trash, count: 1, reason: .mailbox(nil))
        try await Task.sleep(for: .milliseconds(600))
        #expect(shows(window))
        store.refusedAsk = nil
        try await waitUntil("it is gone") { !self.shows(window) }

        let sample = try await MailStore.sample(.bundled, keepsActions: true)
        let quiet = strip(sample)
        defer { quiet.close() }
        sample.refusedAsk = ask
        try await Task.sleep(for: .milliseconds(300))
        #expect(!shows(quiet), "nothing there has a server to do it")
    }

    /// What one mailbox refused is said over Undo for the rest of the action, which the next action takes away with it.
    @Test func aRefusalLeavesTheRestToBeTakenBack() async throws {
        let store = try await heldStore()
        let window = strip(store)
        defer { window.close() }
        let records = Array(SampleData.bundled.actions.prefix(3))
        store.lastAction = RecentAction(action: .done, records: records)
        try await waitUntil("what was done shows") { self.height(window) == UndoStrip.height }
        store.lastAction?.records.removeLast()
        store.refusedAsk = RefusedAsk(id: 1, action: .done, count: 1, reason: .mailbox(nil))
        try await waitUntil("both show") { self.height(window) == 2 * UndoStrip.height + 8 }
        store.lastAction = RecentAction(action: .trash, records: [records[0]])
        try await waitUntil("only the next one does") { self.height(window) == UndoStrip.height }
    }

    /// What comes next takes the old words away: none come back once it is gone, nor stay over it.
    @Test func whatComesNextTakesTheOldWordsAway() async throws {
        #expect(Theme.registerFonts().isEmpty)
        let store = try await heldStore()
        let window = ClickedWindow(UndoStrip().environment(store).frame(width: 340), width: 340, height: 100)
        defer { window.close() }
        let clock = ContinuousClock()
        store.undoneStep = UndoneStep(outcome: .undone, threadIDs: ["thr_1"], subject: "Mail 1")
        let said = clock.now
        try await waitUntil("what was taken back is said") { self.shows(window) }
        store.lastAction = RecentAction(action: .done, records: [SampleData.bundled.actions[0]])
        try await Task.sleep(for: .milliseconds(100))
        store.lastAction = nil
        try await waitUntil("nothing is left to say") { !self.shows(window) }
        #expect(clock.now - said < .seconds(3.5), "sooner than its own four seconds")

        let why = "The server is too busy to do that now. Try again in a few minutes."
        store.refusedAsk = RefusedAsk(id: 1, action: .done, count: 1, reason: .server(why))
        try await waitUntil("the refusal takes two lines") { self.height(window) > UndoStrip.height + 8 }
        store.undoneStep = UndoneStep(outcome: .undone, threadIDs: ["thr_2"], subject: "Mail 2")
        try await waitUntil("only what was taken back is said") { self.height(window) == UndoStrip.height }
    }

    @Test func undoneOneAfterAnotherEachHasItsTime() async throws {
        let store = try await heldStore()
        let window = strip(store)
        defer { window.close() }
        for id in 1...2 {
            store.undoneStep = UndoneStep(outcome: .undone, threadIDs: ["thr_\(id)"], subject: "Mail \(id)")
            try await waitUntil("it is said") { self.shows(window) }
        }
        try await Task.sleep(for: .milliseconds(600))
        #expect(shows(window))
    }

    /// A line on the iPhone has no room for the longest words beside Undo: they take a second one rather than be cut.
    @Test func longWordsTakeASecondLineOnANarrowCard() async throws {
        #expect(Theme.registerFonts().isEmpty)
        let record = SampleData.bundled.actions[0]
        let long = RecentAction(
            action: .blockSender, records: [record], words: "Blocked, and asking them to stop. Undo only unblocks.")
        for (action, width, isHigher) in [
            (long, CGFloat(340), true), (long, 640, false),
            (RecentAction(action: .done, records: [record]), 340, false),
        ] {
            let store = try await heldStore()
            let window = ClickedWindow(UndoStrip().environment(store).frame(width: width), width: width, height: 100)
            defer { window.close() }
            store.lastAction = action
            try await waitUntil("it is said") { self.shows(window) }
            let height = window.host.fittingSize.height
            #expect(isHigher ? height > 40 && height < 60 : height == UndoStrip.height, "\(height) at \(width)")
        }
    }

    /// Whose mail it was is left out before the words take a second line.
    @Test func theSendersNameGivesWayWhereThereIsNoRoomForIt() async throws {
        #expect(Theme.registerFonts().isEmpty)
        let store = try await heldStore()
        let window = ClickedWindow(UndoStrip().environment(store).frame(width: 340), width: 340, height: 100)
        defer { window.close() }
        let key = SenderKey(inboxId: "inb_northwind", address: "news@fernhill.example")
        store.lastAction = RecentAction(
            action: .read, records: [],
            sender: .init(key: key, name: "Fernhill Books", batch: "bat_1", changed: 1_204))
        try await waitUntil("it is said") { self.shows(window) }
        #expect(height(window) == UndoStrip.height)
    }

    /// Undo is whole beside every action's words, short or long: 18 points before the strip's end.
    @Test func undoIsNeverCut() throws {
        #expect(Theme.registerFonts().isEmpty)
        for words in ["Let in.", "Archived.", "Moved to the paper trail as a receipt."] {
            let strip = StripLine(words) { StripButtonLabel(title: "Undo") }
            let end = (370 + NSHostingView(rootView: strip).fittingSize.width) / 2
            let picture = try Picture(of: strip.frame(width: 370).background(.white))
            let ink = stride(from: picture.bounds.maxX, to: 0, by: -0.5).first { x in
                picture.count(in: CGRect(x: x - 0.5, y: 0, width: 0.5, height: picture.bounds.height)) { $0.luma < 90 }
                    > 0
            }
            #expect(try abs(end - #require(ink) - 18) < 1.5, "\(words) \(ink ?? 0) of \(end)")
        }
    }

    @Test func undoIsWholeHoweverLittleRoomTheWordsLeaveIt() throws {
        #expect(Theme.registerFonts().isEmpty)
        func ink(_ width: CGFloat?) throws -> Int {
            let label = StripButtonLabel(title: "Undo").frame(width: width)
            let picture = try Picture(of: label.frame(width: 120).background(.white))
            return picture.count(in: picture.bounds) { $0.luma < 90 }
        }
        let whole = try ink(nil)
        #expect(whole > 50)
        #expect(try abs(ink(30) - whole) * 10 < whole)
    }

    @Test func severalMailsAreLongerToTakeBack() {
        func action(_ count: Int, sender: Bool = false) -> RecentAction {
            let record = SampleData.bundled.actions[0]
            return RecentAction(
                action: .done, records: Array(repeating: record, count: sender ? 0 : count),
                sender: sender
                    ? .init(
                        key: SenderKey(inboxId: "inb_northwind", address: "a@b.example"), name: "A", batch: "bat_1",
                        changed: count) : nil)
        }
        #expect(UndoStrip.time(for: action(1)) == .seconds(6) && UndoStrip.time(for: action(2)) == .seconds(10))
        #expect(UndoStrip.time(for: action(91, sender: true)) == .seconds(10))
        #expect(UndoStrip.time(for: action(1, sender: true)) == .seconds(6))
    }
}
