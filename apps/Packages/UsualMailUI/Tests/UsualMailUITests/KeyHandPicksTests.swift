import Testing
import UsualMailKit

@testable import UsualMailUI

/// The keys that pick rows, and the letters on what is picked (`KeyHand`); and the keys on a sender's page, whose list
/// has mail that no other has.
@MainActor
struct KeyHandPicksTests: KeyHandTesting {
    // MARK: Picking

    @Test func xPicksAndTheLettersSortWhatIsPicked() async throws {
        let window = try await window()
        #expect(!window.type("x"), "nothing is chosen")
        #expect(window.type("jxjjx"))
        #expect(window.picks.ids == ["thr_1", "thr_14"])
        #expect(window.type("e"))
        try await waitUntil("both are archived") { self.touched(window).count == 2 }
        #expect(Set(touched(window)) == ["thr_1", "thr_14"] && !isArchived("thr_2", in: window))
        #expect(!window.picks.isPicking)
        // The row the keys were on went too: they go on from the one in its place.
        window.show(rows("thr_2"))
        #expect(window.cursor.chosen == .row("thr_2"))
        #expect(window.type("xx") && !window.picks.isPicking, "X lets go as well")
    }

    @Test func shiftAndTheArrowsPickOnFromTheChosenRow() async throws {
        let window = try await window(rows: rows("thr_1", "thr_2", "thr_14", "thr_10"))
        let (down, up) = (PressedKey(key: .down, shift: true), PressedKey(key: .up, shift: true))
        #expect(window.press(down) == [true])
        #expect(window.picks.ids == ["thr_1"], "with none chosen, the first in sight")
        #expect(window.press(down, down) == [true, true])
        #expect(window.picks.ids == ["thr_1", "thr_2", "thr_14"])
        #expect(window.press(up) == [true])
        #expect(window.picks.ids == ["thr_1", "thr_2"], "back over the last lets it go")
        // Walked on without Shift, the next stretch is another.
        #expect(window.press(PressedKey(key: .down), PressedKey(key: .down)) == [true, true])
        #expect(window.cursor.chosen == .row("thr_10"))
        #expect(window.press(up) == [true])
        #expect(window.picks.ids == ["thr_1", "thr_2", "thr_14", "thr_10"])
        #expect(window.press(PressedKey(key: .down), down) == [true, false], "the list's end: the Mac beeps")
    }

    @Test func commandAPicksEveryRowAndEscLetsThemGoFirst() async throws {
        let window = try await window()
        #expect(window.type("j"))
        #expect(window.press(PressedKey(key: .all)) == [true])
        #expect(window.picks.isAll && window.picks.ids.count == 3)
        let esc = PressedKey(key: .escape)
        #expect(window.press(esc) == [true])
        #expect(!window.picks.isPicking && window.cursor.chosen == .row("thr_1"))
        #expect(window.press(esc) == [true])
        #expect(window.cursor.chosen == nil)
        #expect(window.press(esc) == [false])
        // In an open mail they are its text's.
        window.nav.open("thr_1")
        #expect(window.press(PressedKey(key: .all), PressedKey(key: .down, shift: true)) == [false, false])
    }

    @Test func bAsksOnceForAllThatIsPicked() async throws {
        let window = try await window()
        #expect(window.type("jxjxb"))
        guard case .snooze(let snoozing)? = window.desk.panel else {
            Issue.record("it asks when")
            return
        }
        #expect(snoozing.target == .picks)
        #expect(window.type("1"))
        try await waitUntil("they wait") { self.touched(window).count == 2 }
        #expect(window.store.lastAction?.action == snoozing.choices[0].input)
        #expect(!window.picks.isPicking)
    }

    @Test func aDraftsRowIsNotPicked() async throws {
        let draft = ListCursor.Row(id: .row("drf_1"), opens: .draft("drf_1"), threads: [])
        let window = try await window(.drafts, rows: [draft])
        #expect(!window.type("jx"))
        #expect(window.press(PressedKey(key: .all), PressedKey(key: .down, shift: true)) == [false, false])
    }

    @Test func readAndUnreadGoByEveryPickedMail() async throws {
        var data = SampleData.bundled
        for index in data.threads.indices where ["thr_1", "thr_2"].contains(data.threads[index].id) {
            data.threads[index].unread = data.threads[index].id == "thr_1"
        }
        let window = try await window(data: data)
        #expect(window.type("jxjx"))
        // The keys are on a read one; the other isn't.
        #expect(window.cursor.chosen == .row("thr_2"))
        #expect(window.hand.place.unread && window.hand.place.read)
        #expect(window.press(PressedKey(key: .types("i"), shift: true)) == [true])
        try await waitUntil("the unread one is read") { self.touched(window) == ["thr_1"] }
    }

    /// Set aside as settled only when they owe every answer: among mixed ones E archives, as it says.
    @Test func onToReplyWhoOwesGoesByEveryPickedMail() async throws {
        var data = SampleData.bundled
        for index in data.threads.indices where ["thr_1", "thr_32"].contains(data.threads[index].id) {
            data.threads[index].answerOwedBy = .them
        }
        let window = try await window(.toReply, rows: rows("thr_1", "thr_32", "thr_16"), data: data)
        #expect(window.type("jxjx"))
        #expect(window.hand.place.owedBy == .them)
        #expect(window.type("jx"))
        #expect(window.picks.ids == ["thr_1", "thr_32", "thr_16"])
        #expect(window.hand.place.owedBy == nil)
    }

    @Test func rowsOfThePageBeforeAreNotPicked() async throws {
        let window = try await window()
        window.nav.show(.pinned)
        #expect(window.press(PressedKey(key: .all), PressedKey(key: .down, shift: true)) == [false, false])
        #expect(!window.picks.isPicking)
        window.show(rows("thr_10"))
        #expect(window.press(PressedKey(key: .all)) == [true])
        #expect(window.picks.ids == ["thr_10"])
    }

    // MARK: A sender's page

    private static let ines = SenderKey(inboxId: "inb_northwind", address: "ines@lumen.example")

    /// Her page over Home, as loaded: one mail of hers waits there, the other is archived, so no list has it.
    private func onHerPage() async throws -> (KeyHandWindow, SenderPage) {
        let store = try await MailStore.sample(.bundled, keepsActions: true)
        let page = store.senderPage(Self.ines)
        await page.load()
        try #require(page.threads.map(\.id) == ["thr_14", "thr_13"])
        try #require(store.lists.thread(id: "thr_13") == nil)
        let window = KeyHandWindow(
            .sender(Self.ines), rows: rows("thr_14", "thr_13"), store: store, mail: { page.thread(id: $0) })
        return (window, page)
    }

    @Test func onASendersPageTheirArchivedMailIsAnyRow() async throws {
        let (window, page) = try await onHerPage()
        #expect(window.type("jj"))
        #expect(window.hand.place.mail?.id == "thr_13" && window.hand.place.mail?.done == true)
        #expect(!window.type("e"), "archived already")
        #expect(window.type("s"))
        try await waitUntil("it is pinned") { self.touched(window) == ["thr_13"] }
        #expect(page.thread(id: "thr_13")?.stack == .setAside)
        #expect(window.type("xkx"))
        #expect(window.picks.ids == ["thr_14", "thr_13"])
        #expect(window.type("e"))
        try await waitUntil("the one that wasn't is archived") { self.touched(window).contains("thr_14") }
        #expect(page.thread(id: "thr_14")?.done == true)
    }

    @Test func fromASendersPageUGoesBackAStepAtATime() async throws {
        let (window, _) = try await onHerPage()
        window.nav = Navigation()
        window.nav.open("thr_14")
        window.nav.openSender(Self.ines, name: "Ines Carvalho")
        window.show(rows("thr_14", "thr_13"))
        #expect(window.type("jo") && window.nav.sender?.reading == "thr_14")
        #expect(window.type("j"))
        #expect(window.nav.sender?.reading == "thr_13", "J goes from mail to mail there too")
        #expect(window.type("u"))
        #expect(window.nav.place == .sender(Self.ines) && window.nav.reading == nil)
        #expect(window.type("u"), "with no mail open it leaves the page")
        #expect(window.nav.place == .tab(.home) && window.nav.reading == "thr_14")
        #expect(window.type("u"))
        #expect(window.nav.reading == nil)
        #expect(!window.type("u"), "a list has no way back")
    }

    @Test func gLeavesASendersPageForAPlace() async throws {
        let (window, _) = try await onHerPage()
        #expect(window.type("gs"))
        #expect(window.nav.place == .pinned && window.nav.sender == nil)
    }
}
