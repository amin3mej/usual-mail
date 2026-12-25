import SwiftUI

/// Settings' Text size section: on the Mac the app's own setting (`TextSizeSetting`), a slider between a small A and a
/// large one; on the iPhone where the system's is, which the app follows.
struct TextSizeSection: View {
    var body: some View {
        #if os(macOS)
            SettingsView.group("Text size", footer: [Self.note]) { TextSizeSlider() }
        #else
            SettingsView.group("Text size", footer: []) { SettingsView.words(Self.note) }
        #endif
    }

    #if os(macOS)
        static let note = "Mails grow with it. ⌘+ and ⌘− change it in any window, and ⌘0 sets it back."
    #else
        static let note =
            "The text is as large as you set it for your iPhone, in Settings, Display & Brightness, Text Size. Larger "
            + "sizes are in Settings, Accessibility, Display & Text Size."
    #endif
}

#if os(macOS)
    /// The slider. Dragged, it is taken once it is let go: the window grows with the text, and the slider under the
    /// pointer with it. A step by a key or by VoiceOver is taken at once.
    struct TextSizeSlider: View {
        @AppStorage(TextSizeSetting.key) private var step = 0
        @State private var hold = SliderHold()

        var body: some View {
            Slider(value: place, in: 0...Self.last, step: 1) {
                Text(verbatim: "Text size")
            } minimumValueLabel: {
                Text(verbatim: "A").sans(11)
            } maximumValueLabel: {
                Text(verbatim: "A").sans(18)
            } onEditingChanged: { editing in
                take(hold.isHeld(editing))
            }
            .labelsHidden()
            .foregroundStyle(Theme.ink)
            .tint(Theme.ink)
            .accessibilityValue(TextSizeSetting.words(step))
        }

        private static let last = Double(TextSizeSetting.largest)

        private var place: Binding<Double> {
            Binding(
                get: { hold.place ?? Double(TextSizeSetting.nearest(step)) },
                set: { take(hold.moves(to: $0)) })
        }

        private func take(_ place: Double?) {
            guard let place else { return }
            step = TextSizeSetting.nearest(Int(place.rounded()))
        }
    }

    /// Where a slider stands while the pointer holds it. Both answer the place to take now, if any.
    struct SliderHold {
        private(set) var place: Double?
        private var held = false

        mutating func moves(to place: Double) -> Double? {
            self.place = place
            return held ? nil : letGo()
        }

        mutating func isHeld(_ held: Bool) -> Double? {
            self.held = held
            return held ? nil : letGo()
        }

        private mutating func letGo() -> Double? {
            defer { place = nil }
            return place
        }
    }
#endif
