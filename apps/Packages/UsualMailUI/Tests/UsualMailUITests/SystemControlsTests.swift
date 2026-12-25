import AppKit
import SwiftUI
import Testing
import UsualMailKit

@testable import UsualMailUI

/// The system's controls in a page of Settings at the text size (`SystemControls`): the Mac draws their words at one
/// size whatever font they are in, so larger ones are the app's. At the standard size they are the system's own, drawn
/// alike to the pixel.
@MainActor
struct SystemControlsTests {
    private func window(_ row: some View, at size: DynamicTypeSize = .large) -> ClickedWindow {
        ClickedWindow(
            SettingsView.page { SettingsView.group("Section") { row } }
                .dynamicTypeSize(size)
                .environment(\.colorScheme, .light),
            width: 700, height: 220)
    }

    /// What `row` looks like in a page of Settings, once two pictures of it are the same.
    private func picture(_ row: some View, at size: DynamicTypeSize = .large) async throws -> Picture {
        let window = window(row, at: size)
        defer { window.close() }
        try await pause(.milliseconds(600))
        var picture = try Picture(window)
        try await waitUntil("it stands still") {
            guard let next = try? Picture(window) else { return false }
            defer { picture = next }
            return next.differences(from: picture) == 0
        }
        return picture
    }

    enum Control: CaseIterable {
        case toggle, toggleOfTwoLines, menuPicker, button, smallButton, prominentButton

        @MainActor @ViewBuilder var ours: some View {
            switch self {
            case .toggle: Toggle("Open at login", isOn: .constant(true)).rowSwitch()
            case .toggleOfTwoLines: Toggle(isOn: .constant(false)) { twoLines }.rowSwitch()
            case .menuPicker: MenuPicker("Swipe left", .constant("Archive"), ["Archive", "Pin"]) { $0 }
            case .button: Button("Remove") {}.borderedButton()
            case .smallButton: Button("Remove") {}.borderedButton(small: true)
            case .prominentButton: Button("Save") {}.borderedButton(prominent: true).tint(Theme.ink)
            }
        }

        /// A form's switches are the smallest in the app's windows; in one AppKit hosts, as here, only when told so.
        @MainActor @ViewBuilder var systems: some View {
            switch self {
            case .toggle: Toggle("Open at login", isOn: .constant(true)).toggleStyle(.switch).controlSize(.mini)
            case .toggleOfTwoLines:
                Toggle(isOn: .constant(false)) { twoLines }.toggleStyle(.switch).controlSize(.mini)
            case .menuPicker:
                Picker(selection: .constant("Archive")) {
                    ForEach(["Archive", "Pin"], id: \.self) { Text(verbatim: $0).tag($0) }
                } label: {
                    Text(verbatim: "Swipe left").foregroundStyle(Theme.ink)
                }
                .pickerStyle(.menu)
                .tint(Theme.secondary)
            case .button: Button("Remove") {}.buttonStyle(.bordered)
            case .smallButton: Button("Remove") {}.buttonStyle(.bordered).controlSize(.small)
            case .prominentButton: Button("Save") {}.buttonStyle(.borderedProminent).tint(Theme.ink)
            }
        }

        @MainActor @ViewBuilder private var twoLines: some View {
            Text(verbatim: "Pin and snooze with keys")
            Text(verbatim: "J and K go from mail to mail")
        }
    }

    @Test(arguments: Control.allCases)
    func atTheStandardSizeItIsTheSystemsOwn(_ control: Control) async throws {
        let (ours, systems) = (try await picture(control.ours), try await picture(control.systems))
        #expect(ours.ink() != nil && ours.differences(from: systems) == 0)
    }

    // MARK: Sizes

    /// The sizes the system has are few: the nearest by height, so none is ever smaller with larger text.
    @Test func aControlTakesTheSystemsNearestSize() {
        let standard: [SwiftUI.ControlSize] = [.mini, .small, .regular, .large, .extraLarge]
        for control in standard {
            #expect(SystemControls.size(control, at: .large) == control)
            #expect(SystemControls.size(control, at: .accessibility3) == .extraLarge)
            let sizes = TextSizeSetting.steps.compactMap { step in
                standard.firstIndex(of: SystemControls.size(control, at: step))
            }
            #expect(sizes == sizes.sorted(), "\(control): \(sizes)")
        }
        #expect(SystemControls.size(.mini, at: .xLarge) == .mini && SystemControls.size(.mini, at: .xxLarge) == .small)
        #expect(SystemControls.size(.regular, at: .xLarge) == .large)
    }

    /// A form draws its switches at the smallest size and lays its words out for that one.
    @Test(arguments: [
        (DynamicTypeSize.large, CGSize(width: 36, height: 16)), (.accessibility3, CGSize(width: 80, height: 36)),
    ])
    func aSwitchGrowsAndStandsInTheMiddleOfItsWords(size: DynamicTypeSize, expected: CGSize) async throws {
        let window = window(
            Toggle(isOn: .constant(true)) { Text(verbatim: "Open at login").sans(SettingsType.body) }.rowSwitch(),
            at: size)
        defer { window.close() }
        try await waitUntil("the switch is there") { !window.views(NSSwitch.self).isEmpty }
        try await pause(.milliseconds(600))
        let place = window.frame(of: try #require(window.views(NSSwitch.self).first))
        #expect(place.size == expected)
        // The row's words, apart from the section's title above it.
        let words = CGRect(x: 0, y: place.minY - 6, width: place.minX - 20, height: place.height + 12)
        let ink = try #require(try Picture(window).ink(in: words))
        #expect(abs(ink.midY - place.midY) <= 0.1 * place.height + 1, "words \(ink), switch \(place)")
    }

    /// The words at the right end of a row, grown as the row's own and on one line with them.
    @Test func aMenuPickersWordsGrow() async throws {
        let picker = MenuPicker("Swipe left", .constant("Archive"), ["Archive", "Pin"]) { $0 }
        func ink(_ size: DynamicTypeSize) async throws -> CGRect {
            let picture = try await picture(picker, at: size)
            // Under the section's title: the name at the left; in the right half the words and the two arrows.
            let half = CGRect(x: 0, y: 0, width: 350, height: 220)
            let name = try #require(picture.lines(in: half).last)
            let words = try #require(picture.lines(in: half.offsetBy(dx: 350, dy: 0)).first)
            #expect(abs(name.midY - words.midY) < 2, "\(name), \(words) at \(size)")
            return words
        }
        let (standard, large) = (try await ink(.large), try await ink(.accessibility3))
        #expect(large.width > 1.8 * standard.width && large.maxX < 690, "\(standard), \(large)")
        for size in [DynamicTypeSize.xLarge, .xxxLarge] { _ = try await ink(size) }
    }

    @Test func aButtonsWordsGrowWholeInItsBorder() {
        func size(_ button: some View, _ size: DynamicTypeSize) -> CGSize {
            NSHostingView(rootView: button.dynamicTypeSize(size)).fittingSize
        }
        for small in [false, true] {
            let button = Button("Remove from the server") {}.borderedButton(small: small)
            let (standard, large) = (size(button, .large), size(button, .accessibility3))
            let words = (small ? SystemControls.smallWords : SystemControls.words) * TextSize.growth(.accessibility3)
            let width = ("Remove from the server" as NSString)
                .size(withAttributes: [.font: NSFont.systemFont(ofSize: words)]).width
            #expect(large.width >= width && large.height > words, "\(large), the words \(width)")
            #expect(large.height > standard.height && large.width > 2 * standard.width)
        }
    }

    // MARK: The date field

    @MainActor private final class Chosen { var date = Date(timeIntervalSince1970: 1_795_000_000) }

    @Test func theDateFieldShowsAndChangesItsDateInItsTimeZone() async throws {
        let chosen = Chosen()
        let zone = try #require(TimeZone(identifier: "Asia/Tokyo"))
        let range = chosen.date...chosen.date.addingTimeInterval(86_400)
        let field = DateField(
            title: "When it goes out", date: Binding(get: { chosen.date }, set: { chosen.date = $0 }),
            elements: [.yearMonthDay, .hourMinute], range: range)
        for size in [DynamicTypeSize.large, .accessibility3] {
            let window = ClickedWindow(
                field.dynamicTypeSize(size).environment(\.timeZone, zone), width: 700, height: 120)
            defer { window.close() }
            let shown = try #require(window.views(NSDatePicker.self).first)
            #expect(shown.dateValue == chosen.date && shown.timeZone == zone)
            #expect(shown.datePickerElements == [.yearMonthDay, .hourMinute])
            #expect(shown.minDate == range.lowerBound && shown.maxDate == range.upperBound)
            #expect(shown.accessibilityLabel() == "When it goes out")
            let words = try #require(shown.font).pointSize
            #expect(abs(words - 13 * TextSize.growth(size)) < 0.01, "\(words) at \(size)")
            #expect(shown.controlSize == (size == .large ? .regular : .extraLarge))
            // As tall as its words want, never cut.
            #expect(window.frame(of: shown).height >= words)
        }
        // The person's change goes to the binding.
        let window = ClickedWindow(field, width: 700, height: 120)
        defer { window.close() }
        let shown = try #require(window.views(NSDatePicker.self).first)
        shown.dateValue = chosen.date.addingTimeInterval(3_600)
        #expect(shown.sendAction(shown.action, to: shown.target))
        #expect(chosen.date == range.lowerBound.addingTimeInterval(3_600))
    }
}
