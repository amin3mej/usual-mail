import AppKit
import SwiftUI
import Testing

@testable import UsualMailKit
@testable import UsualMailUI

/// The sheet for a month's receipts and invoices (`PapersSheet`) in a window, over the sample's mail: in November Harbor
/// & Pine has one, Kestrel's invoice, and in August nobody has any.
@MainActor
@Suite(.serialized)
struct PapersSheetTests {
    private static let window = CGSize(width: 1512, height: 982)
    private static let november = Month(year: 2026, month: 11)
    private let file = "2026-11-15 Kestrel Roasters, Invoice-2026-118.pdf"

    /// The sheet once its papers are here, over a window of `size`.
    private func open(
        _ bench: PapersBench, _ month: Month = november, over size: CGSize = window, text: DynamicTypeSize = .large,
        done: @escaping () -> Void = {}
    ) async throws -> (window: ClickedWindow, month: MonthPapers, saving: PapersSaving) {
        let store = try await MailStore.sample()
        let papers = try #require(store.monthPapers(of: "inb_harbor", in: month))
        let saving = bench.saving()
        let window = ClickedWindow(
            PapersSheet(papers, saving: saving, done: done).environment(store).environment(\.windowSize, size)
                .dynamicTypeSize(text),
            width: 460, height: 600)
        try await waitUntil("its papers are here") { papers.papers != nil }
        try await pause(.milliseconds(300))
        return (window, papers, saving)
    }

    @Test func returnSavesTheMonthAndThenClosesTheSheet() async throws {
        let bench = try PapersBench()
        var done = 0
        let sheet = try await open(bench) { done += 1 }
        defer { sheet.window.close() }
        #expect(sheet.month.papers?.map(\.threadId) == ["thr_6"])
        #expect(try sheet.window.press(.enter))
        try await waitUntil("it is saved") { sheet.saving.step == .saved(bench.place) }
        #expect(bench.saved == [PapersBench.name: [file, "\(PapersBench.name).csv"]] && done == 0)
        try await pause(.milliseconds(300))
        #expect(try sheet.window.press(.enter))
        #expect(done == 1)
    }

    @Test func withNothingInTheMonthThereIsNothingToSave() async throws {
        let bench = try PapersBench()
        let sheet = try await open(bench, Month(year: 2026, month: 8))
        defer { sheet.window.close() }
        #expect(sheet.month.papers == [])
        #expect(try !sheet.window.press(.enter))
        #expect(sheet.saving.phase == .ready && bench.asked.isEmpty)
    }

    @Test func whatDidntComeIsAskedForAgain() async throws {
        let bench = try PapersBench()
        bench.refused = ["Invoice-2026-118.pdf": "The mailbox closed the connection."]
        let sheet = try await open(bench)
        defer { sheet.window.close() }
        try sheet.window.press(.enter)
        try await waitUntil("it didn't come") { sheet.saving.phase.isShort }
        bench.refused = [:]
        try await pause(.milliseconds(300))
        try sheet.window.press(.enter)
        try await waitUntil("it is saved") { sheet.saving.step == .saved(bench.place) }
        #expect(bench.asked.count == 2 && bench.saved.count == 1)
    }

    /// What is on its way is of the month that was chosen before.
    @Test func anotherInboxCallsTheSavingOff() async throws {
        let bench = try PapersBench()
        bench.holds = true
        let sheet = try await open(bench)
        defer { sheet.window.close() }
        try sheet.window.press(.enter)
        try await waitUntil("its file is asked for") { bench.asked.count == 1 }
        sheet.month.inboxId = "inb_personal"
        try await waitUntil("it is called off") { sheet.saving.phase == .ready }
        try await waitUntil("the other's are here") { sheet.month.papers?.count == 3 }
        bench.giveAll()
        try await pause(.milliseconds(200))
        #expect(bench.saved.isEmpty && sheet.saving.phase == .ready)
    }

    @Test func leftItCallsTheSavingOff() async throws {
        let bench = try PapersBench()
        bench.holds = true
        var done = 0
        let sheet = try await open(bench) { done += 1 }
        try sheet.window.press(.enter)
        try await waitUntil("its file is asked for") { bench.asked.count == 1 }
        try await pause(.milliseconds(300))
        #expect(try !sheet.window.press(.enter), "it is under way")
        #expect(try sheet.window.press(.escape))
        #expect(done == 1)
        sheet.window.close()
        try await waitUntil("it is called off") { sheet.saving.phase == .ready }
        bench.giveAll()
        try await pause(.milliseconds(200))
        #expect(bench.saved.isEmpty)
    }

    /// So it doesn't jump from one month to the next.
    @Test func itIsAsTallWhateverAMonthHolds() async throws {
        for month in [Self.november, Month(year: 2026, month: 8)] {
            let sheet = try await open(try PapersBench(), month)
            defer { sheet.window.close() }
            #expect(sheet.window.host.fittingSize == CGSize(width: 460, height: 600), "\(month.name)")
        }
        let small = try await open(try PapersBench(), over: CGSize(width: 820, height: 560))
        defer { small.window.close() }
        #expect(small.window.host.fittingSize == CGSize(width: 460, height: 512))
    }

    /// Over the buttons they would leave the list no room.
    @Test func atTheLargestTextItsWordsAreInTheList() async throws {
        func grows(_ text: DynamicTypeSize) async throws -> Bool {
            let bench = try PapersBench()
            bench.refused = ["Invoice-2026-118.pdf": String(repeating: "The mailbox closed the connection. ", count: 5)]
            let sheet = try await open(bench, over: CGSize(width: 820, height: 560), text: text)
            defer { sheet.window.close() }
            let before = sheet.window.scrolledHeight
            try sheet.window.press(.enter)
            try await waitUntil("it didn't come") { sheet.saving.phase.isShort }
            try await pause(.milliseconds(600))
            return sheet.window.scrolledHeight > before + 30
        }
        let (largest, usual) = (try await grows(.accessibility5), try await grows(.large))
        #expect(largest && !usual)
    }

    // MARK: Where it opens from

    @Test func theReceiptsTabBeginsWithIt() async throws {
        let store = try await MailStore.sample()
        var opened: [String?] = []
        func click(_ tab: UsualMailUI.Tab) async throws {
            let window = ClickedWindow(
                CategoryListView(tab: tab, inboxId: "inb_harbor", open: { _ in })
                    .environment(\.openPapers, OpenPapersAction { opened.append($0) }).environment(store),
                width: 600, height: 500)
            defer { window.close() }
            try await pause(.milliseconds(900))
            try window.click(300, Theme.page.top + 16)
        }
        try await click(.receipts)
        #expect(opened == ["inb_harbor"])
        try await click(.reads)
        #expect(opened.count == 1)
    }

    /// A server before 0.4.0 can't list them.
    @Test func withoutAServerThatListsThemItIsNowhere() async throws {
        let store = try await heldStore()
        func opens(on server: ServerInfo) async throws -> Bool {
            store.serverInfo = server
            var opens: Bool?
            let window = ClickedWindow(
                CanOpen { opens = $0 }.modifier(PapersInWindow()).environment(store), width: 200, height: 200)
            defer { window.close() }
            try await waitUntil("it is there") { opens != nil }
            return opens == true
        }
        /// How tall the tab's list is, whose first line would be the button.
        func list(on server: ServerInfo) async throws -> CGFloat {
            store.serverInfo = server
            let open = store.hasPapers ? OpenPapersAction { _ in } : nil
            let window = ClickedWindow(
                CategoryListView(tab: .receipts, inboxId: nil, open: { _ in })
                    .environment(\.openPapers, open).environment(store),
                width: 600, height: 900)
            defer { window.close() }
            try await pause(.milliseconds(900))
            return window.scrolledHeight
        }
        let old = ServerInfo(name: "usual-mail", version: "0.3.0", apiVersion: 1)
        let new = ServerInfo(name: "usual-mail", version: "0.4.0", apiVersion: 1, papers: true)
        let (older, newer) = (try await opens(on: old), try await opens(on: new))
        #expect(!older && newer)
        let button = NSHostingView(
            rootView: SavePapersButton(inboxId: nil).environment(\.openPapers, OpenPapersAction { _ in }))
        let (without, with) = (try await list(on: old), try await list(on: new))
        #expect(with - without == button.fittingSize.height + 24, "\(without), \(with)")
    }
}

/// Says whether the window it is in can open the sheet.
private struct CanOpen: View {
    let told: (Bool) -> Void
    @Environment(\.openPapers) private var open

    var body: some View { Color.clear.onAppear { told(open != nil) } }
}

extension PapersSaving.Phase {
    fileprivate var isShort: Bool { if case .short = self { true } else { false } }
}
