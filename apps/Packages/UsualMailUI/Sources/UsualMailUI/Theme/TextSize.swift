import SwiftUI
import UsualMailDesign

/// How large the app's text is. Every size written in a view is the design's, at the standard text size, and grows with
/// the environment's text size: on the iPhone the system's own setting, on the Mac the app's (`TextSizeSetting`), since
/// macOS never sets one and its own text ignores it. What stands beside text grows with it: icons (`Icon.view`), sender
/// pictures (`Avatar`) and the lengths chosen for the text (`Grown`). Bars stop growing where their height does
/// (`barTextSize`).
enum TextSize {
    /// How many times the design's size text is, as iOS's own body text grows. One measure for every size, so the
    /// design's proportions stay. Never under one: the design's smallest words are 10 points already.
    static func growth(_ size: DynamicTypeSize) -> CGFloat {
        switch size {
        case .xLarge: 19 / 17
        case .xxLarge: 21 / 17
        case .xxxLarge: 23 / 17
        case .accessibility1: 28 / 17
        case .accessibility2: 33 / 17
        case .accessibility3: 40 / 17
        case .accessibility4: 47 / 17
        case .accessibility5: 53 / 17
        default: 1
        }
    }

    /// A length chosen for the design's text, grown, in whole points so edges stay sharp.
    static func grown(_ length: CGFloat, at size: DynamicTypeSize) -> CGFloat {
        let growth = growth(size)
        return growth == 1 ? length : (length * growth).rounded()
    }

    /// The narrowest window that holds what the design puts on a line, at the design's size.
    static let leastWindow: CGFloat = 640

    /// Whether what the design puts beside each other on a line stands under each other: at the accessibility sizes,
    /// where a line has room for one of them. Not on a Mac whose window is as much wider as the text is larger.
    static func stacksLines(at size: DynamicTypeSize, window: CGFloat) -> Bool {
        size.isAccessibilitySize && window < grown(leastWindow, at: size)
    }

    /// The largest size for what keeps its place while text grows (`barTextSize`): iOS's own bars stop there too.
    static let largestInBars = DynamicTypeSize.xxxLarge

    /// A length of such a thing, grown as far as it grows.
    static func grownInBars(_ length: CGFloat, at size: DynamicTypeSize) -> CGFloat {
        grown(length, at: min(size, largestInBars))
    }
}

extension EnvironmentValues {
    /// `TextSize.stacksLines` for the window a view is in; for one that doesn't know its window, as on a phone.
    var stacksLines: Bool { TextSize.stacksLines(at: dynamicTypeSize, window: windowSize.width) }
}

/// A length chosen for the design's text that grows with it: `ScaledMetric`, for the Mac too.
@propertyWrapper
struct Grown: DynamicProperty {
    @Environment(\.dynamicTypeSize) private var textSize
    private let length: CGFloat

    init(wrappedValue: CGFloat) { length = wrappedValue }

    var wrappedValue: CGFloat { TextSize.grown(length, at: textSize) }
}

extension View {
    /// A frame whose lengths were chosen for the design's text, grown with the text size.
    func grownFrame(
        width: CGFloat? = nil, height: CGFloat? = nil, alignment: Alignment = .center
    ) -> some View {
        modifier(GrownFrame(width: width, height: height, alignment: alignment))
    }

    /// The same for a least width and height, and a greatest width.
    func grownFrame(
        minWidth: CGFloat? = nil, maxWidth: CGFloat? = nil, minHeight: CGFloat? = nil, alignment: Alignment = .center
    ) -> some View {
        modifier(GrownLimits(minWidth: minWidth, maxWidth: maxWidth, minHeight: minHeight, alignment: alignment))
    }

    /// How many lines the design gives a text, and two more where a line holds only a few words (`stacksLines`). It
    /// takes the height of those it has.
    func lines(_ limit: Int) -> some View {
        modifier(GrownLines(limit: limit))
    }

    /// Words that are never cut, a button's name or a row's time: on one line, as wide as they are, and on a few where
    /// a line may not hold them (`stacksLines`).
    func wholeLine() -> some View {
        modifier(WholeLine())
    }

    /// Geist Sans at one of the design's sizes, grown with the text size.
    func sans(_ size: CGFloat, weight: UsualFontWeight = .regular) -> some View {
        modifier(GrownFont { Theme.sans(size, weight: weight, at: $0) })
    }

    /// The system's own face at one of the design's sizes, grown with the text size: its symbols, and code.
    func systemFace(
        _ size: CGFloat, weight: Font.Weight = .regular, design: Font.Design = .default
    ) -> some View {
        modifier(GrownFont { .system(size: size * TextSize.growth($0), weight: weight, design: design) })
    }

    /// Prociono, the wordmark's face, grown with the text size.
    func wordmark(_ size: CGFloat) -> some View {
        modifier(GrownFont { Theme.wordmark(size, at: $0) })
    }

    /// For what keeps its place while text grows, a bar or a row's own button: it grows with the text size too, and
    /// stops where a bar's words would no longer fit its height.
    func barTextSize() -> some View {
        dynamicTypeSize(...TextSize.largestInBars)
    }

    /// For what a sheet or a popover holds: on the Mac it begins again at the system's text size, whatever the size of
    /// the window it is on, and so takes the app's for itself.
    func presentedTextSize() -> some View {
        #if os(macOS)
            appTextSize()
        #else
            self
        #endif
    }

    /// What a bar's button is, shown large in the middle of the iPhone's screen while a finger is held on it at the
    /// accessibility sizes, as iOS's own bars do: a bar stops growing before the text does (`barTextSize`).
    func largeContent(_ title: String, _ icon: Icon) -> some View {
        #if os(iOS)
            accessibilityShowsLargeContentViewer {
                Label {
                    Text(verbatim: title)
                } icon: {
                    icon.image
                }
            }
        #else
            self
        #endif
    }

    /// For a card or a sheet the design has room for: at the accessibility sizes, where it may be taller than the room
    /// it is given, it scrolls there.
    func scrollsWhenLarge() -> some View {
        modifier(ScrollsWhenLarge())
    }
}

extension Text {
    /// Geist Sans as `View.sans` sets it, and at the accessibility sizes as tall as its words. A stack that shares out
    /// a height gives a text what is left of it; on a screen with three pixels to a point that is now and then a hair
    /// less than the text asked for, and it would keep its first line alone.
    @MainActor func sans(_ size: CGFloat, weight: UsualFontWeight = .regular) -> some View {
        modifier(GrownFont { Theme.sans(size, weight: weight, at: $0) }).modifier(WholeWords())
    }
}

/// What the design puts beside each other on a line, and under each other where a line has room for one of them
/// (`stacksLines`).
struct LineOrStack<Content: View>: View {
    var alignment: VerticalAlignment = .center
    /// Between them on the line; under each other they are 4 apart.
    var spacing: CGFloat? = nil
    @ViewBuilder let content: Content
    @Environment(\.stacksLines) private var stacks

    /// Two stacks rather than one `AnyLayout`: with that in its headers, the Feed didn't come back to its place.
    var body: some View {
        if stacks {
            VStack(alignment: .leading, spacing: 4) { content }
        } else {
            HStack(alignment: alignment, spacing: spacing) { content }
        }
    }
}

/// The room a `LineOrStack` leaves between two parts while they are on a line.
struct LineSpacer: View {
    var minLength: CGFloat = 0
    @Environment(\.stacksLines) private var stacks

    var body: some View {
        if !stacks { Spacer(minLength: minLength) }
    }
}

/// The dot a `LineOrStack` has between two quiet links while they are on a line.
struct LineDot: View {
    @Environment(\.stacksLines) private var stacks

    var body: some View {
        if !stacks { Text(verbatim: "·").sans(10).foregroundStyle(Theme.time) }
    }
}

private struct ScrollsWhenLarge: ViewModifier {
    @Environment(\.dynamicTypeSize) private var textSize

    func body(content: Content) -> some View {
        if textSize.isAccessibilitySize {
            FittedScroll(floor: 0) { content }
        } else {
            content
        }
    }
}

private struct WholeWords: ViewModifier {
    @Environment(\.dynamicTypeSize) private var textSize

    func body(content: Content) -> some View {
        content.fixedSize(horizontal: false, vertical: textSize.isAccessibilitySize)
    }
}

private struct GrownFont: ViewModifier {
    @Environment(\.dynamicTypeSize) private var textSize
    let font: (DynamicTypeSize) -> Font

    func body(content: Content) -> some View { content.font(font(textSize)) }
}

private struct GrownFrame: ViewModifier {
    @Environment(\.dynamicTypeSize) private var textSize
    let width: CGFloat?
    let height: CGFloat?
    let alignment: Alignment

    func body(content: Content) -> some View {
        content.frame(
            width: width.map { TextSize.grown($0, at: textSize) },
            height: height.map { TextSize.grown($0, at: textSize) }, alignment: alignment)
    }
}

private struct GrownLimits: ViewModifier {
    @Environment(\.dynamicTypeSize) private var textSize
    let minWidth: CGFloat?
    let maxWidth: CGFloat?
    let minHeight: CGFloat?
    let alignment: Alignment

    func body(content: Content) -> some View {
        content.frame(
            minWidth: minWidth.map { TextSize.grown($0, at: textSize) },
            maxWidth: maxWidth.map { TextSize.grown($0, at: textSize) },
            minHeight: minHeight.map { TextSize.grown($0, at: textSize) }, alignment: alignment)
    }
}

private struct WholeLine: ViewModifier {
    @Environment(\.stacksLines) private var stacks

    func body(content: Content) -> some View {
        content.lines(1).fixedSize(horizontal: !stacks, vertical: true)
    }
}

private struct GrownLines: ViewModifier {
    @Environment(\.stacksLines) private var stacks
    let limit: Int

    func body(content: Content) -> some View {
        content.lineLimit(stacks ? limit + 2 : limit).fixedSize(horizontal: false, vertical: true)
    }
}
