import SwiftUI

#if os(macOS)
    /// The Mac app's own text size: macOS has none that apps follow, as the iPhone has. One for every window, kept on
    /// this Mac as a step up from the design's size, changed with ⌘+ and ⌘−, in the View menu or in Settings'
    /// Appearance tab.
    enum TextSizeSetting {
        static let key = "UsualMailTextSize"

        /// The design's own size, and up from there by iOS's steps. Its two largest are left out: a line in the
        /// smallest window would hold a word or two.
        static let steps: [DynamicTypeSize] = [
            .large, .xLarge, .xxLarge, .xxxLarge, .accessibility1, .accessibility2, .accessibility3,
        ]

        static let largest = steps.count - 1

        /// The step there is nearest `step`, whatever is kept.
        static func nearest(_ step: Int) -> Int { min(max(step, 0), largest) }

        static func size(_ step: Int) -> DynamicTypeSize { steps[nearest(step)] }

        /// How large a step's text is beside the design's, in words.
        static func words(_ step: Int) -> String { "\(Int((TextSize.growth(size(step)) * 100).rounded()))%" }

        /// The size a window opens at: the design's, larger with the text as far as a laptop's screen holds it with the
        /// mail window still in sight.
        static func window(_ size: CGSize, at step: Int) -> CGSize {
            let growth = TextSize.growth(Self.size(step))
            return CGSize(width: min(size.width * growth, 1000), height: min(size.height * growth, 860))
        }
    }

    extension View {
        /// The app's text size, for a window's root: everything in the window follows it, sheets and menus too.
        public func appTextSize() -> some View { modifier(AppTextSize()) }
    }

    extension Scene {
        /// The size a window of text opens at, larger with the app's text size.
        public func grownDefaultSize(_ size: CGSize) -> some Scene { GrownWindow(content: self, size: size) }
    }

    private struct GrownWindow<Content: Scene>: Scene {
        let content: Content
        let size: CGSize
        @AppStorage(TextSizeSetting.key) private var step = 0

        var body: some Scene { content.defaultSize(TextSizeSetting.window(size, at: step)) }
    }

    private struct AppTextSize: ViewModifier {
        @AppStorage(TextSizeSetting.key) private var step = 0

        func body(content: Content) -> some View { content.dynamicTypeSize(TextSizeSetting.size(step)) }
    }

    /// The View menu's text sizes, named as Messages names its own.
    struct TextSizeItems: View {
        @AppStorage(TextSizeSetting.key) private var step = 0

        var body: some View {
            Button("Make Text Bigger") { step = TextSizeSetting.nearest(step + 1) }
                .keyboardShortcut("+")
                .disabled(step >= TextSizeSetting.largest)
            Button("Make Text Normal Size") { step = 0 }
                .keyboardShortcut("0")
                .disabled(step <= 0)
            Button("Make Text Smaller") { step = TextSizeSetting.nearest(step - 1) }
                .keyboardShortcut("-")
                .disabled(step <= 0)
        }
    }
#endif
