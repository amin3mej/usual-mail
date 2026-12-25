import AppKit
import SwiftUI
import Testing

@testable import UsualMailKit
@testable import UsualMailUI

/// What opens over a window, sheets and popovers, at the app's text size: each takes it for itself (on the Mac they
/// begin again at the system's), and stays within the window it is on.
@MainActor
struct PresentedSizeTests {
    /// Every sheet and popover the Mac shows. One that takes no size shows its words at the design's over a window
    /// whose text is twice as large.
    @Test func everySheetAndPopoverTakesTheAppsTextSize() throws {
        let sources = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .appendingPathComponent("../../Sources/UsualMailUI").standardized
        let files = try #require(FileManager.default.enumerator(at: sources, includingPropertiesForKeys: nil))
            .compactMap { $0 as? URL }.filter { $0.pathExtension == "swift" }
        // Where a word begins by the letters alone: by Unicode's rules `content.sheet` is one.
        let opens = try Regex(#"\b(sheet|popover)\(\s*(isPresented|item):"#).wordBoundaryKind(.simple)
        var (found, without) = (0, [String]())
        for file in files {
            let text = Self.onTheMac(try String(contentsOf: file, encoding: .utf8))
            for match in text.matches(of: opens) {
                found += 1
                let shown = Self.closure(in: text[match.range.lowerBound...])
                if !["presentedTextSize()", "popoverMenu()", "inSettingsSheet("].contains(where: shown.contains) {
                    without.append("\(file.lastPathComponent): \(shown.prefix(80))")
                }
            }
        }
        #expect(found >= 15 && without.isEmpty, "\(found) found, without a size: \(without)")
    }

    /// What the Mac's window opens itself, over all it shows, is as much over that window as what a page opens: a
    /// sheet that doesn't know its size runs past a small one.
    @Test func whatTheWindowOpensItselfKnowsItsSize() throws {
        let file = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .appendingPathComponent("../../Sources/UsualMailUI/Shell/MailWindow.swift")
        let window = try String(contentsOf: file, encoding: .utf8)
        let opens = window.ranges(of: /\.modifier\(\w+InWindow\(/)
        // Outside them, so theirs too.
        let after = window[try #require(opens.last).upperBound...]
        #expect(opens.count >= 5 && after.contains(".environment(\\.windowSize, windowSize)"))
    }

    /// A file's lines without those compiled for the iPhone alone.
    private static func onTheMac(_ text: String) -> String {
        /// Whether each condition around a line lets it through.
        var open: [Bool] = []
        return text.split(separator: "\n", omittingEmptySubsequences: false).filter { line in
            let words = line.trimmingCharacters(in: .whitespaces)
            if words.hasPrefix("#if") {
                open.append(words != "#if os(iOS)")
            } else if words == "#else" || words.hasPrefix("#elseif") {
                open[open.count - 1] = words != "#elseif os(iOS)"
            } else if words == "#endif" {
                open.removeLast()
            } else {
                return !open.contains(false)
            }
            return false
        }
        .joined(separator: "\n")
    }

    /// What a call shows: the closure after its arguments.
    private static func closure(in call: Substring) -> Substring {
        func end(_ from: Substring.Index, _ opening: Character, _ closing: Character) -> Substring.Index {
            var depth = 0
            for index in call[from...].indices {
                if call[index] == opening { depth += 1 }
                if call[index] == closing { depth -= 1 }
                if depth == 0 { return index }
            }
            return call.endIndex
        }
        guard let bracket = call.firstIndex(of: "(") else { return "" }
        let after = call[end(bracket, "(", ")")...]
        guard let brace = after.firstIndex(of: "{") else { return "" }
        return call[brace..<end(brace, "{", "}")]
    }

    /// The app's own menus: at the text size, and scrolling where that makes one taller than the window it opens in.
    @Test func aMenuTallerThanItsWindowScrolls() throws {
        func height(step: Int, window: CGFloat) throws -> CGFloat {
            let own = try OwnDefaults()
            own.defaults.set(step, forKey: TextSizeSetting.key)
            let menu = Color.gray.frame(width: 260, height: 900).popoverMenu()
                .environment(\.windowSize, CGSize(width: 1512, height: window))
                .defaultAppStorage(own.defaults)
            return NSHostingView(rootView: menu).fittingSize.height
        }
        #expect(try height(step: 6, window: 560) == 560 - 2 * MailLayout.gap)
        #expect(try height(step: 6, window: 982) == 900)
        // However low the window, a few of its rows show; and at the design's size it is as it always was.
        #expect(try height(step: 6, window: 200) == 320)
        #expect(try height(step: 0, window: 560) == 900)
    }

    /// The Mac's calendar keeps its size whatever the text's: from the size where its days would be small beside
    /// everything else, the day and the time are a field.
    @Test(arguments: [DynamicTypeSize.large, .xxLarge, .xxxLarge, .accessibility3])
    func sendingLaterIsChosenInWordsAsLargeAsTheRest(size: DynamicTypeSize) async throws {
        #expect(Theme.registerFonts().isEmpty)
        let window = ClickedWindow(
            SendTimePicker(time: .constant(Date(timeIntervalSinceNow: 86_400))) {}.dynamicTypeSize(size),
            width: 600, height: 500)
        defer { window.close() }
        try await waitUntil("it is there") { !window.views(NSDatePicker.self).isEmpty }
        let picker = try #require(window.views(NSDatePicker.self).first)
        let isField = size >= .xxxLarge
        #expect(picker.datePickerStyle == (isField ? .textFieldAndStepper : .clockAndCalendar))
        if isField { #expect(try abs(#require(picker.font).pointSize - 13 * TextSize.growth(size)) < 0.1) }
        // It opens beside the button, in the composer's own window.
        #expect(window.host.fittingSize.width < 400 && window.host.fittingSize.height < 300)
    }

    // MARK: Sheets in a small window

    nonisolated static let windows = [CGSize(width: 1512, height: 982), CGSize(width: 820, height: 560)]

    /// A sheet of `store`'s over a window of `size`, at rest, with the text as large as the Mac's gets.
    private func largest(_ sheet: some View, _ store: MailStore, over size: CGSize) async throws -> ClickedWindow {
        #expect(Theme.registerFonts().isEmpty)
        let window = ClickedWindow(
            sheet.environment(store).environment(\.windowSize, size).environment(\.colorScheme, .light)
                .dynamicTypeSize(TextSizeSetting.size(TextSizeSetting.largest)),
            width: size.width, height: size.height)
        try await waitUntil("it is there") { window.scrolledHeight > 0 }
        try await pause(.milliseconds(700))
        window.fit()
        try await pause(.milliseconds(300))
        return window
    }

    /// Within the window it is on, with its title, what scrolls and its buttons one under the other, none of them cut.
    private func expectWhole(_ sheet: ClickedWindow, over size: CGSize) throws {
        let bounds = sheet.host.bounds
        #expect(bounds.width <= size.width - 48 && bounds.height <= size.height - 48, "\(bounds) over \(size)")
        let scroll = sheet.frame(of: try #require(sheet.views(NSScrollView.self).first))
        let picture = try Picture(sheet)
        let title = try #require(picture.ink(in: CGRect(x: 0, y: 0, width: bounds.width, height: scroll.minY)))
        #expect(title.minY > 24 && title.maxY < scroll.minY, "\(title) over \(scroll)")
        let foot = CGRect(x: 0, y: scroll.maxY, width: bounds.width, height: bounds.maxY - scroll.maxY)
        let buttons = try #require(picture.ink(in: foot))
        #expect(buttons.minY >= scroll.maxY + 4 && buttons.maxY <= bounds.maxY - 24, "\(buttons) under \(scroll)")
        // As far from the end as the words are from the start.
        #expect(abs(bounds.maxX - buttons.maxX - 24) < 4 && title.minX >= 24, "\(title) \(buttons) in \(bounds)")
    }

    @Test(arguments: windows)
    func aRulesSheetKeepsItsButtonsAndRoomForItsChoices(over size: CGSize) async throws {
        let store = try await RuleServer(fits: 91).store()
        let mail = try #require(await store.currentThread(id: "thr_4"))
        let form = RuleAsk.new(try #require(SenderLink(mail)), mail: mail).form(in: store)
        form.place = .archive
        let sheet = try await largest(RuleSheet(form) { _ in }, store, over: size)
        defer { sheet.close() }
        try expectWhole(sheet, over: size)
        // More than half of it, however small the window: the rule's words and its switch are the last of what scrolls.
        #expect(try #require(sheet.views(NSScrollView.self).first).frame.height > size.height / 2)
    }

    @Test(arguments: windows)
    func aMonthsReceiptsKeepTheirButtonsAndRoomForSome(over size: CGSize) async throws {
        let store = try await MailStore.sample()
        let month = try #require(store.monthPapers(of: "inb_personal", in: Month(year: 2026, month: 11)))
        let saving = try PapersBench().saving()
        let sheet = try await largest(PapersSheet(month, saving: saving) {}, store, over: size)
        defer { sheet.close() }
        #expect(month.papers?.count == 3)
        try expectWhole(sheet, over: size)
        #expect(try #require(sheet.views(NSScrollView.self).first).frame.height > size.height / 2)
    }

    @Test(arguments: windows)
    func howAnInboxSendsKeepsItsButtons(over size: CGSize) async throws {
        let store = try await heldStore()
        let inbox = try #require(store.lists.inbox(id: "inb_harbor"))
        let sheet = try await largest(SendingSheet(inbox: inbox) {}, store, over: size)
        defer { sheet.close() }
        try expectWhole(sheet, over: size)
    }
}
