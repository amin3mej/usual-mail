import AppKit
import SwiftUI
import Testing
import UsualMailKit

@testable import UsualMailUI

/// How the app grows with its text size (`TextSize`): what grows, how far, and what then stands under each other.
@MainActor
struct TextSizeTests {
    private let sizes = DynamicTypeSize.allCases

    @Test func textGrowsAsTheSystemsBodyTextAndNeverShrinks() {
        #expect(TextSize.growth(.large) == 1)
        #expect(sizes.filter { $0 < .large }.allSatisfy { TextSize.growth($0) == 1 }, "10 points are small already")
        for (smaller, larger) in zip(sizes, sizes.dropFirst()) where larger > .large {
            #expect(TextSize.growth(smaller) < TextSize.growth(larger), "\(larger)")
        }
        // 17 points at the standard size are 23 at the largest of the ordinary sizes and 53 at the largest of all.
        #expect(TextSize.growth(.xxxLarge) * 17 == 23)
        #expect(abs(TextSize.growth(.accessibility5) * 17 - 53) < 0.001)
    }

    @Test func lengthsGrowInWholePointsAndAreTheDesignsOwnAtTheStandardSize() {
        #expect(TextSize.grown(10.5, at: .large) == 10.5)
        #expect(TextSize.grown(10, at: .xLarge) == 11)
        #expect(TextSize.grown(32, at: .accessibility3) == 75)
    }

    @Test func aFrameChosenForTheTextGrowsWithIt() throws {
        func size(_ view: some View, at size: DynamicTypeSize) -> CGSize {
            NSHostingView(rootView: view.dynamicTypeSize(size)).fittingSize
        }
        let frame = Color.black.grownFrame(width: 40, height: 20)
        #expect(size(frame, at: .large) == CGSize(width: 40, height: 20))
        #expect(size(frame, at: .xxxLarge) == CGSize(width: 54, height: 27))
        let least = Color.black.grownFrame(minWidth: 40, minHeight: 20)
        #expect(size(least, at: .xxxLarge) == CGSize(width: 54, height: 27))
        // Up to a width, in more room than that.
        let most = Color.black.frame(height: 10).grownFrame(maxWidth: 100)
        let drawn = try Picture(of: most.dynamicTypeSize(.xxxLarge).frame(width: 300).background(.white))
        #expect(drawn.ink()?.width == 135)
    }

    @Test func barsStopGrowingWhereTheirHeightDoes() {
        #expect(TextSize.grownInBars(16, at: .xxLarge) == TextSize.grown(16, at: .xxLarge))
        #expect(TextSize.grownInBars(16, at: .xxxLarge) == 22)
        #expect(TextSize.grownInBars(16, at: .accessibility5) == 22)
    }

    @Test func linesStackOnlyWhereTheWindowCannotHoldThem() {
        // A phone, whichever, and a view that knows no window.
        for size in sizes {
            #expect(TextSize.stacksLines(at: size, window: 402) == size.isAccessibilitySize)
            #expect(TextSize.stacksLines(at: size, window: 0) == size.isAccessibilitySize)
        }
        // On the Mac a window may be as much wider as the text is larger.
        #expect(TextSize.stacksLines(at: .accessibility3, window: 820))
        #expect(!TextSize.stacksLines(at: .accessibility3, window: 1512))
        #expect(TextSize.stacksLines(at: .accessibility1, window: 1053))
        #expect(!TextSize.stacksLines(at: .accessibility1, window: 1054))
    }

    // MARK: Bars and the rail

    /// An icon's growth comes off its capsule's ends, so the bars keep their places.
    @Test func aBarsControlsKeepTheirHeightAndTheIconsTheirWidth() {
        for measures in [ControlSize.mac, ControlSize.phone] {
            #expect(measures.grown(at: .large) == measures)
            for size in sizes {
                let grown = measures.grown(at: size)
                #expect(grown.height == measures.height && grown.spacing == measures.spacing)
                let icon = { (measures: ControlMeasures) in
                    BarFit.capsule(
                        nil, inset: measures.inset - measures.taken, spacing: 6, words: { _ in 0 }, measures: measures)
                }
                #expect(icon(grown) == icon(measures), "\(size)")
                #expect(grown.icon < grown.height && grown.text < grown.height)
            }
        }
        #expect(ControlSize.mac.grown(at: .xxxLarge).icon == 22)
        #expect(ControlSize.mac.grown(at: .accessibility5) == ControlSize.mac.grown(at: .xxxLarge))
    }

    /// Settings' names take the whole of the design's card, so with larger words they need a wider one.
    @Test func settingsTabsAreNamedWhereTheirGrownNamesFit() {
        #expect(Theme.registerFonts().isEmpty)
        #expect(SettingsTab.showsNames(cardWidth: 700, at: .large))
        #expect(!SettingsTab.showsNames(cardWidth: 700, at: .xLarge))
        let row = TopBar.items(place: .settings, reading: false, alerts: true).filter { $0 != .gap }
        for size in TextSizeSetting.steps {
            let least = TextSize.grownInBars(MailLayout.designCenter, at: size)
            #expect(SettingsTab.showsNames(cardWidth: least, at: size))
            let measures = ControlSize.mac.grown(at: size)
            let names = BarFit.width(
                row, title: { item in if case .settings(let tab) = item { tab.title } else { nil } },
                measures: measures)
            #expect(names + measures.spacing <= least, "\(size): \(names) in \(least)")
        }
        // On the iPhone a grown name has less room beside the other icons.
        let room = BarFit.width(
            TopBar.items(place: .settings, reading: false, compact: true, alerts: true),
            title: { $0 == .settings(.rules) ? "Rules" : nil })
        #expect(SettingsTab.rules.isNamed(room: room, alerts: true))
        #expect(!SettingsTab.rules.isNamed(room: room, alerts: true, at: .xxxLarge))
    }

    @Test func theOpenRailIsAsWideAsItsNamesAtEverySize() throws {
        #expect(Theme.registerFonts().isEmpty)
        #expect(RailFit.labelStart(at: .large) == RailFit.labelStart)
        #expect(RailFit.openWidth(at: .large) == RailFit.openWidth)
        for size in TextSizeSetting.steps {
            let (start, width) = (RailFit.labelStart(at: size), RailFit.openWidth(at: size))
            // The icon stays in the middle of the button's first 32 points, 6 before the name.
            #expect(start == RailFit.button / 2 + ControlSize.mac.grown(at: size).icon / 2 + 6)
            for name in [AddMailboxSheet.gmailTitle, AddMailboxSheet.mailboxTitle, "Snoozed 99+", "All inboxes"] {
                let words = BarFit.measure(name, size: ControlSize.mac.grown(at: size).text)
                #expect(words <= width - start - RailFit.labelEnd, "\(name) at \(size): \(words) in \(width)")
            }
        }
        // Wider, it reaches the card in a window it didn't.
        #expect(!RailFit.reachesCard(room: 200) && RailFit.reachesCard(room: 200, at: .xxxLarge))
        #expect(RailFit.openWidth(at: .accessibility3) == RailFit.openWidth(at: .xxxLarge))
        #expect(RailLook(isOpen: true, textSize: .xxxLarge).width == RailFit.openWidth(at: .xxxLarge))
        #expect(RailLook(textSize: .xxxLarge).width == RailFit.button)
    }

    // MARK: Windows and sheets

    @Test func theCardWidensWithTheTextAndTheSidesGiveWay() {
        let design = CGSize(width: 1512, height: 982)
        let grown = MailLayout(size: design, growth: TextSize.growth(.xxxLarge))
        #expect(grown.center == 947 && grown.side == 272.5, "\(grown)")
        // As far as the rail's room, and in the smallest window not at all: it had none to give.
        let largest = MailLayout(size: design, growth: TextSize.growth(.accessibility3))
        #expect(largest.side == MailLayout.minSide && largest.center == 1380, "\(largest)")
        let smallest = CGSize(width: 820, height: 560)
        #expect(MailLayout(size: smallest, growth: 2) == MailLayout(size: smallest))
        // The classic inbox's card is wider still, as far as the sides go.
        let wide = MailLayout(size: design, wide: true, growth: TextSize.growth(.xxxLarge))
        #expect(wide.center == 1147 && wide.side == 172.5, "\(wide)")
        #expect(MailLayout(size: design, wide: true, growth: 40 / 17) == largest)
    }

    @Test func aSheetWidensWithTheTextAsFarAsItsFormAndItsWindow() {
        let window = CGSize(width: 1512, height: 982)
        #expect(SheetWidth.grown(420, at: .large, window: window) == 420)
        #expect(SheetWidth.grown(420, at: .xLarge, window: window) == 469)
        #expect(SheetWidth.grown(420, at: .accessibility3, window: window) == SheetWidth.widestForm)
        #expect(SheetWidth.grown(420, at: .accessibility3, window: .zero) == SheetWidth.widestForm, "no window known")
        #expect(SheetWidth.grown(420, at: .accessibility3, window: CGSize(width: 700, height: 500)) == 652)
        #expect(SheetWidth.grown(600, at: .accessibility3, window: CGSize(width: 500, height: 500)) == 600)
        // One without a form goes as far as the window.
        #expect(SheetWidth.grown(600, at: .accessibility3, window: window, widest: .infinity) == 1412)
        #expect(SheetWidth.grown(700, at: .accessibility3, window: window, widest: .infinity) == 1464)
    }

    @Test func aSheetOfOneHeightGrowsAsFarAsItsWindow() {
        let window = CGSize(width: 1512, height: 982)
        #expect(SheetHeight.grown(640, at: .large, window: window) == 640)
        #expect(SheetHeight.grown(640, at: .accessibility3, window: window) == 934)
        #expect(SheetHeight.grown(640, at: .large, window: CGSize(width: 820, height: 560)) == 512)
        #expect(SheetHeight.grown(640, at: .accessibility3, window: .zero) == 640, "no window known")
    }

    @Test func theWordmarkLeavesWhereACardWouldCoverIt() {
        let (design, small) = (CGSize(width: 1512, height: 982), CGSize(width: 820, height: 560))
        let steps = [Onboarding.Step.whereToRun, .server]
        for window in [design, small] {
            #expect(steps.allSatisfy { !PairingLayout.covers($0, in: window, at: .large) }, "\(window)")
        }
        #expect(PairingLayout.covers(.server, in: small, at: .xxxLarge))
        #expect(PairingLayout.covers(.server, in: design, at: .accessibility3))
        #expect(!PairingLayout.covers(.whereToRun, in: design, at: .accessibility3), "a lower card")
        #expect(!PairingLayout.covers(.welcome, in: small, at: .accessibility3), "its words start under it")
    }

    /// A card is offered the window's height itself; only its width says what stands on a line.
    @Test func aFirstRunStepKnowsHowWideItsWindowIs() {
        #expect(OnboardingLayout.window(CGSize(width: 820, height: 560)) == CGSize(width: 820, height: 0))
    }

    @Test func theGoogleGuideKeepsMoreOfItsStepsWithLargerText() {
        let plan = { (growth: CGFloat) in
            GuideLayout.plan(above: 600, regular: 150, compact: 100, room: 400, spacing: 12, growth: growth)
        }
        #expect(plan(1) == GuideLayout.Plan(above: 238, file: 150, compact: false))
        #expect(plan(2) == GuideLayout.Plan(above: 288, file: 100, compact: true))
    }

    /// The room under the card's last row, where the sample's marker lies.
    @Test func theCardKeepsRoomForAGrownMarker() {
        #expect(SampleMarker.room(at: .large) == UndoStrip.height + 20)
        #expect(SampleMarker.room(at: .xxxLarge) == TextSize.grown(UndoStrip.height, at: .xxxLarge) + 20)
        #expect(SampleMarker.room(at: .accessibility5) == SampleMarker.room(at: .xxxLarge))
    }
}

/// The Mac's own setting (`TextSizeSetting`), and the menus that change it.
@MainActor
struct TextSizeSettingTests {
    @Test func theStepsGoUpFromTheDesignsSize() {
        #expect(TextSizeSetting.steps.first == .large && TextSizeSetting.steps == TextSizeSetting.steps.sorted())
        #expect(
            (0...TextSizeSetting.largest).map(TextSizeSetting.words) == [
                "100%", "112%", "124%", "135%", "165%", "194%", "235%",
            ])
    }

    @Test func whateverIsKeptIsAStepThereIs() {
        #expect(TextSizeSetting.nearest(-3) == 0 && TextSizeSetting.size(-3) == .large)
        #expect(TextSizeSetting.nearest(2) == 2 && TextSizeSetting.size(2) == .xxLarge)
        #expect(TextSizeSetting.nearest(99) == 6 && TextSizeSetting.size(99) == .accessibility3)
    }

    @Test func aWindowOfTextOpensLargerAsFarAsALaptopHoldsIt() {
        let composer = CGSize(width: 620, height: 560)
        #expect(TextSizeSetting.window(composer, at: 0) == composer)
        let grown = TextSizeSetting.window(composer, at: 1)
        #expect(abs(grown.width - 692.9) < 0.1 && abs(grown.height - 625.9) < 0.1, "\(grown)")
        #expect(TextSizeSetting.window(composer, at: 6) == CGSize(width: 1000, height: 860))
    }

    /// The app's windows follow what is kept, at once, and what is presented over one says it for itself: it begins
    /// again at the system's size (`presentedTextSize`).
    @Test func aWindowAndWhatIsPresentedOnItFollowTheSetting() async throws {
        let own = try OwnDefaults()
        own.defaults.set(4, forKey: TextSizeSetting.key)
        let seen = Seen()
        let view = Color.clear
            .frame(width: 300, height: 200)
            .background { SizeProbe { seen.window = $0 } }
            .popover(isPresented: .constant(true)) {
                SizeProbe { seen.plain = $0 }
                    .overlay { SizeProbe { seen.presented = $0 }.presentedTextSize() }
                    .frame(width: 80, height: 40)
            }
            .appTextSize()
            .defaultAppStorage(own.defaults)
        let window = ClickedWindow(view, width: 300, height: 200)
        defer { window.close() }
        try await waitUntil("the popover is there") { seen.presented != nil }
        #expect(seen.window == .accessibility1 && seen.presented == .accessibility1)
        #expect(seen.plain == .large, "a popover starts at the system's size: were it not so, nobody had to say it")
        own.defaults.set(0, forKey: TextSizeSetting.key)
        try await waitUntil("both follow") { seen.window == .large && seen.presented == .large }
    }

    @MainActor private final class Seen {
        var window: DynamicTypeSize?
        var plain: DynamicTypeSize?
        var presented: DynamicTypeSize?
    }

    /// Tells the text size it is given.
    private struct SizeProbe: View {
        @Environment(\.dynamicTypeSize) private var size
        let tell: (DynamicTypeSize) -> Void

        var body: some View {
            Color.clear.onChange(of: size, initial: true) { tell($1) }
        }
    }

    /// The window grows with the text, and the slider under the pointer with it.
    @Test func theSliderSetsTheSizeOnceItIsLetGo() async throws {
        let own = try OwnDefaults()
        let window = ClickedWindow(
            TextSizeSlider().frame(width: 300).padding(20).defaultAppStorage(own.defaults), width: 340, height: 64)
        defer { window.close() }
        try await pause(.milliseconds(700))
        func kept() -> Int { own.defaults.integer(forKey: TextSizeSetting.key) }
        let line = window.host.bounds.midY
        try window.mouse(.leftMouseDown, 50, line)
        for x: CGFloat in stride(from: 60, through: 170, by: 10) { try window.mouse(.leftMouseDragged, x, line) }
        try await pause(.milliseconds(200))
        #expect(kept() == 0)
        try window.mouse(.leftMouseUp, 170, line)
        try await waitUntil("half way is taken") { kept() == 3 }
        try window.click(300, line)
        try await waitUntil("the largest is") { kept() == TextSizeSetting.largest }
        try window.click(45, line)
        try await waitUntil("the design's is") { kept() == 0 }
    }

    /// An arrow key and VoiceOver change it without beginning or ending anything.
    @Test func aStepIsTakenAtOnce() {
        var hold = SliderHold()
        #expect(hold.moves(to: 1) == 1)
        #expect(hold.place == nil)
        #expect(hold.isHeld(true) == nil)
        #expect(hold.moves(to: 2) == nil)
        #expect(hold.moves(to: 3) == nil)
        #expect(hold.place == 3)
        #expect(hold.isHeld(false) == 3)
        #expect(hold.place == nil)
        #expect(hold.moves(to: 2) == 2)
    }

    /// The two letters beside it are buttons that go a step.
    @Test func itsLettersGoAStep() async throws {
        let own = try OwnDefaults()
        let window = ClickedWindow(
            TextSizeSlider().frame(width: 300).padding(20).defaultAppStorage(own.defaults), width: 340, height: 64)
        defer { window.close() }
        func letters() -> [NSButton] {
            window.host.subviews.compactMap { $0 as? NSButton }.sorted { $0.frame.minX < $1.frame.minX }
        }
        func kept() -> Int { own.defaults.integer(forKey: TextSizeSetting.key) }
        try await waitUntil("its letters are there") { letters().count == 2 }
        // Never `performClick`: it runs the main loop inside itself, which ends a run of many tests without a word.
        func press(_ letter: Int) throws {
            let frame = letters()[letter].frame
            try window.click(frame.midX, frame.midY)
        }
        try press(1)
        try await waitUntil("a step up is taken") { kept() == 1 }
        try press(1)
        try await waitUntil("and the next") { kept() == 2 }
        try press(0)
        try await waitUntil("and one down") { kept() == 1 }
    }

    // MARK: The menus

    @MainActor private final class Updates: NSObject, NSMenuDelegate {
        var updated: [String] = []
        func menuNeedsUpdate(_ menu: NSMenu) { updated.append(menu.title) }
    }

    /// As it opens, a menu is told to bring its items up to date; before a key pressed with ⌘ each of the bar's is.
    @Test func theMenusCatchUpBeforeAShortcut() {
        let (bar, updates) = (NSMenu(title: "bar"), Updates())
        for title in ["File", "View"] {
            let menu = NSMenu(title: title)
            menu.delegate = updates
            let item = NSMenuItem(title: title, action: nil, keyEquivalent: "")
            item.submenu = menu
            bar.addItem(item)
        }
        bar.addItem(NSMenuItem(title: "no menu", action: nil, keyEquivalent: ""))
        MenuRefresh.catchUp(bar)
        #expect(updates.updated == ["File", "View"])
        MenuRefresh.catchUp(nil)
        #expect(updates.updated.count == 2)
    }
}
