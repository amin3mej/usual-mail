import AppKit
import SwiftUI
import Testing

@testable import UsualMailKit
@testable import UsualMailUI

/// Settings' "Usage" and the note in the window's corner as they are drawn, at each of the Mac's text sizes.
@MainActor
struct UsageSectionTests {
    /// In a card as wide as a form gets, and in narrower ones down to the smallest window's: the table, or its rows
    /// where the columns don't fit. A form gives a table the height of its words on one line, and cut off its last
    /// line.
    @Test(arguments: TextSizeSetting.steps, [744, 560, 480] as [CGFloat])
    func everyJobAndTheTotalAreThereWhole(size: DynamicTypeSize, width: CGFloat) async throws {
        #expect(Theme.registerFonts().isEmpty)
        let store = try await heldStore()
        var usage = SampleData.bundled.aiUsage
        // The period with the longest numbers is the one it opens on.
        usage.periods.today = usage.periods.last30Days
        store.aiUsage = usage
        let window = ClickedWindow(
            SettingsView.page { AIUsageSection() }.environment(store).environment(\.colorScheme, .light)
                .dynamicTypeSize(size), width: width, height: 1000)
        defer { window.close() }
        try await pause(.milliseconds(700))
        let picture = try Picture(window)
        // What is in ink at the start of the lines: the section's name, the periods, each job and the total.
        let names = picture.lines(in: CGRect(x: 0, y: 0, width: 90, height: 1000), darker: 60)
        #expect(names.count == 5, "\(names)")
        let least = 8 * TextSize.growth(size)
        #expect(names.allSatisfy { $0.height >= least && $0.minX >= 29 }, "\(names)")
        // Under the total its own numbers or the box's margin, and since when it is counted.
        #expect(try #require(names.last).maxY + 2 * least < window.scrolledHeight, "\(names)")
        // The box ends with them: a table that is measured with a number cut would leave a line empty there.
        let every = picture.lines(in: CGRect(x: 0, y: 0, width: width - 40, height: 1000), darker: 225, gap: 3)
        let (foot, last) = (try #require(every.last), try #require(every.dropLast().last))
        #expect(foot.minY - last.maxY < 30 * TextSize.growth(size), "\(last), \(foot)")
        // Nor past the box's margin at the end of the lines.
        let past = picture.lines(in: CGRect(x: width - 29, y: 0, width: 29, height: 1000), darker: 200)
        #expect(past.isEmpty, "\(past)")
    }

    /// On one line at the design's size; larger, on up to three, all of it, in a corner that is narrower then.
    @Test func theActivityNoteIsReadToItsEnd() async throws {
        #expect(Theme.registerFonts().isEmpty)
        let store = try await heldStore()
        store.aiStatus = AiStatus(state: .working, pending: 1284)
        let words = try #require(ActivityWords.lines(inboxes: store.lists.inboxes, status: store.aiStatus).first)
        func height(_ view: some View, _ size: DynamicTypeSize, width: CGFloat = 130) -> CGFloat {
            NSHostingView(rootView: view.environment(store).dynamicTypeSize(size).frame(width: width))
                .fittingSize.height
        }
        let note = ActivityNote(window: CGSize(width: 1512, height: 982))
        #expect(height(note, .large) == height(Text(verbatim: "Line").sans(10), .large))
        for size in [DynamicTypeSize.xLarge, .xxLarge, .xxxLarge] {
            // As tall as its words without a limit, and those on more than one line.
            let whole = height(Text(verbatim: words).sans(10), size)
            #expect(height(note, size) == whole && whole > height(note, size, width: 400), "\(size)")
        }
        // No larger than a bar's words.
        #expect(height(note, .accessibility3) == height(note, .xxxLarge))
    }
}
