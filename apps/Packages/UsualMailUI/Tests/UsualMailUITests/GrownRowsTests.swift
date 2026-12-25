import AppKit
import SwiftUI
import Testing
import UsualMailDesign

@testable import UsualMailKit
@testable import UsualMailUI

/// What stands beside each other on a line, as the text grows: a row's title and its time, a section's title and
/// "Archive all", the strip's words and its button. Drawn and read pixel by pixel.
@MainActor
struct GrownRowsTests {
    /// The list's width on the smallest iPhone there is, and on the one in most hands.
    nonisolated static let phones: [CGFloat] = [343, 370]

    private func size(_ view: some View, at size: DynamicTypeSize, window: CGFloat = 0) -> CGSize {
        let shown = view.dynamicTypeSize(size).environment(\.windowSize, CGSize(width: window, height: 700))
        return NSHostingView(rootView: shown).fittingSize
    }

    @Test func whatHasNoRoomOnALineStandsUnderEachOther() {
        let parts = LineOrStack(spacing: 6) {
            Color.black.frame(width: 100, height: 20)
            LineSpacer(minLength: 12)
            LineDot()
            Color.black.frame(width: 80, height: 10)
        }
        let line = size(parts, at: .large)
        #expect(line.height == 20 && line.width > 100 + 12 + 80)
        #expect(size(parts, at: .xxxLarge).height == 20)
        // Without the room between them, nor the dot.
        #expect(size(parts, at: .accessibility3) == CGSize(width: 100, height: 20 + 4 + 10))
        // A Mac's window as much wider as the text is larger holds them on a line.
        #expect(size(parts, at: .accessibility3, window: 1512).width > 100 + 12 + 80)
        #expect(size(parts, at: .accessibility3, window: 820).height == 34)
    }

    /// A line of a phone holds a word or two of the largest text: two more lines there, and no more than those.
    @Test func whatHasNoRoomOnALineTakesTwoMore() {
        Theme.registerFonts()
        let long = String(repeating: "The harbour shoot, ", count: 12)
        func lines(_ limit: Int, at size: DynamicTypeSize, window: CGFloat = 0) -> Int {
            func height(_ words: String) -> CGFloat {
                self.size(Text(verbatim: words).sans(12).lines(limit).frame(width: 343), at: size, window: window)
                    .height
            }
            return Int((height(long) / height("The")).rounded())
        }
        #expect(lines(1, at: .large) == 1 && lines(1, at: .xxxLarge) == 1 && lines(1, at: .accessibility5) == 3)
        #expect(lines(2, at: .large) == 2 && lines(2, at: .accessibility1) == 4)
        #expect(lines(1, at: .accessibility3, window: 1512) == 1, "a Mac's window holds them on one")
    }

    /// On one line, or the title over "Archive all", each whole and in the middle.
    @Test(arguments: DynamicTypeSize.allCases)
    func aSectionsTitleNeverMeetsArchiveAll(size: DynamicTypeSize) async throws {
        #expect(Theme.registerFonts().isEmpty)
        let store = try await heldStore()
        let section = SectionMails(rows: [.row("thr_1"), .row("thr_2")], mails: ["thr_1", "thr_2"])
        func picture(_ view: some View, width: CGFloat? = nil) throws -> Picture {
            try Picture(of: view.environment(store).dynamicTypeSize(size).frame(width: width).background(.white))
        }
        /// As wide as its words are on one line, in the colours they have here.
        func wide(_ words: String, _ points: CGFloat, _ weight: UsualFontWeight = .regular) throws -> CGFloat {
            try #require(picture(Text(verbatim: words).sans(points, weight: weight).fixedSize()).ink()).width
        }
        let title = try wide("Previous 7 days", 12, .semibold)
        let archive = try wide(ArchiveAll.words, 10)
        for width in Self.phones {
            let shown = try picture(SectionTitle(title: "Previous 7 days", section: section), width: width)
            let lines = shown.lines(darker: 215)
            let parts = lines.count == 1 ? shown.parts(darker: 215, gap: 8 * TextSize.growth(size)) : lines
            #expect(parts.count == 2, "\(parts) in \(width)")
            #expect(abs(parts[0].width - title) < 2 && abs(parts[1].width - archive) < 2, "\(parts) in \(width)")
            #expect(abs(parts[0].midX - width / 2) < 2, "\(parts) in \(width)")
            if lines.count > 1 { #expect(abs(parts[1].midX - width / 2) < 2, "\(parts) in \(width)") }
            // Never on two lines while one has the room.
            #expect(lines.count == (title + 2 * archive + 24 > width ? 2 : 1) || size < .accessibility1)
        }
    }

    /// Two parts that can both grow would halve the line, and a long subject lose the end it has room for.
    @Test(arguments: [DynamicTypeSize.large, .xLarge, .xxLarge, .xxxLarge])
    func aRowsTitleHasTheLineUpToTheTime(size: DynamicTypeSize) async throws {
        #expect(Theme.registerFonts().isEmpty)
        let store = try await heldStore()
        var thread = try #require(store.lists.thread(id: "thr_1"))
        thread.subject = "Contract renewal for 2027, with the terms for the second and the third year in full"
        var draft = try #require(store.lists.drafts(inbox: nil).first)
        (draft.subject, draft.state) = (thread.subject, .queued)
        draft.sendAt = store.now.addingTimeInterval(86_400)
        let rows = [
            AnyView(HomeItem(thread: thread, inbox: nil, when: "Yesterday") {}),
            AnyView(DraftRow(draft: draft, inbox: store.lists.inbox(id: draft.inboxId), now: store.now)),
        ]
        for (row, width) in rows.flatMap({ row in Self.phones.map { (row, $0) } }) {
            let picture = try Picture(
                of: row.environment(store).dynamicTypeSize(size).frame(width: width).background(.white))
            let line = try #require(picture.lines(darker: 215).first)
            // The last of the title ends where the time's room begins: 12 and the two gaps around it, and less than a
            // letter or two that no longer fitted.
            let parts = picture.parts(in: line, darker: 215, gap: 14)
            let end = try #require(parts.last)
            let title = try #require(parts.dropLast().last)
            #expect(abs(end.maxX - width) < 2 && end.minX - title.maxX < 34 * TextSize.growth(size), "\(parts)")
        }
    }

    /// The strip's words, and under them its button where a phone has no room beside them, as far from one end of it as
    /// from the other.
    @Test(arguments: DynamicTypeSize.allCases)
    func theStripKeepsItsMargins(size: DynamicTypeSize) throws {
        #expect(Theme.registerFonts().isEmpty)
        for width in Self.phones {
            let strip = StripLine("Moved to the paper trail as a receipt.") { StripButtonLabel(title: "Undo") }
                .dynamicTypeSize(size).frame(maxWidth: width)
            let wide = NSHostingView(rootView: strip).fittingSize.width
            let picture = try Picture(of: strip.frame(width: width).background(.white))
            let lines = picture.lines(darker: 90)
            let (first, last) = (try #require(lines.first), try #require(lines.last))
            let start = (width - wide) / 2
            #expect(wide <= width && first.minX >= start + 15, "\(lines) of \(wide) in \(width)")
            #expect(try #require(lines.map(\.maxX).max()) <= start + wide - 15, "\(lines) of \(wide) in \(width)")
            // Under its words the button's name begins where they do.
            #expect((lines.count > 1) == size.isAccessibilitySize)
            if lines.count > 1 { #expect(abs(first.minX - last.minX) < 3, "\(lines)") }
        }
    }

    /// What was taken back is said without one: only the words, in the middle of it.
    @Test(arguments: DynamicTypeSize.allCases)
    func aStripWithoutAButtonIsNoLargerThanItsWords(size: DynamicTypeSize) throws {
        let words = "Mail 1 is back in the Inbox"
        let strip = StripLine(words) {}.dynamicTypeSize(size).frame(maxWidth: 343)
        let shown = NSHostingView(rootView: strip).fittingSize
        let ink = try #require(try Picture(of: strip.background(.white)).ink(darker: 90))
        // On two lines the first one's last space is there, unseen.
        let space = 1 + 4 * TextSize.growth(size)
        #expect(ink.minX >= 15 && abs(ink.minX - (shown.width - ink.maxX)) < space, "\(ink) in \(shown)")
        let alone = Text(verbatim: words).sans(12).fixedSize(horizontal: false, vertical: true)
            .grownFrame(minHeight: StripButtonLabel.height).frame(maxWidth: 343 - 32)
        #expect(shown.height == self.size(alone, at: size).height + UndoStrip.height - StripButtonLabel.height)
    }

    /// A dark button's words take more lines where a phone has no room for them on one, and none meets its edge, also
    /// where something under it wants the room, as a list does under the notice of a mailbox that stopped.
    @Test(arguments: DynamicTypeSize.allCases)
    func aButtonsWordsStayInsideIt(size: DynamicTypeSize) throws {
        #expect(Theme.registerFonts().isEmpty)
        let page = VStack(spacing: 0) {
            DarkButtonLabel(title: "Reconnect on the dashboard").dynamicTypeSize(size)
            Color.white
        }
        let picture = try Picture(of: page.frame(width: 280, height: 220).background(.white))
        func rows(_ isIt: (Pixel) -> Bool) -> [CGFloat] {
            stride(from: 0, to: 220, by: 1).filter { y in
                picture.count(in: CGRect(x: 100, y: y, width: 80, height: 1), where: isIt) > 0
            }
        }
        let button = rows { $0.luma < 90 }
        let words = rows { $0.luma > 150 }.filter { $0 <= button.last ?? 0 }
        let (top, height) = (try #require(words.first), CGFloat(button.count))
        let under = try height - 1 - #require(words.last)
        #expect(button.first == 0 && min(top, under) > 6 * TextSize.growth(size), "\(top), \(under) of \(height)")
        #expect(size.isAccessibilitySize || height == TextSize.grown(32, at: size), "\(height)")
    }

    /// Who, when and what of a mail in the Inbox and in Search: beside each other, or under each other from one edge.
    @Test(arguments: DynamicTypeSize.allCases)
    func aMailsLineComesApartOnlyWhereItHasNoRoom(size: DynamicTypeSize) throws {
        let line = MailLine {
            Color.clear.frame(width: 20, height: 20)
        } sender: {
            MailLineSender(name: "Dana Whitfield", count: nil, strong: true)
        } label: {
            EmptyView()
        } subject: {
            Text(verbatim: "Contract renewal").sans(12).lines(1)
        } trailing: {
            MailLineEnd(hasAttachments: false, date: "9:12", strong: true)
        }
        let picture = try Picture(of: line.dynamicTypeSize(size).frame(width: 343).background(.white))
        let lines = picture.lines(darker: 200)
        #expect(lines.count == (size.isAccessibilitySize ? 3 : 1), "\(lines)")
        #expect(lines.allSatisfy { abs($0.minX - lines[0].minX) < 3 }, "\(lines)")
        #expect(size.isAccessibilitySize || lines[0].maxX > 335, "the time ends the line: \(lines)")
    }

    /// Always there, it stops growing with the bars, and the lists end above it.
    @Test(arguments: DynamicTypeSize.allCases)
    func theSamplesMarkerFitsAPhone(size: DynamicTypeSize) {
        #expect(Theme.registerFonts().isEmpty)
        let marker = SampleMarker().environment(\.sampleExit, SampleExit(leave: {})).dynamicTypeSize(size)
        let fits = NSHostingView(rootView: marker).fittingSize
        let under = SampleMarker.room(at: size) - fits.height
        #expect(fits.width < 343 && under >= 20 && under < 25, "\(fits), \(under) under it")
    }
}
