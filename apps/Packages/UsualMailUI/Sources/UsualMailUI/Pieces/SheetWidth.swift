#if os(macOS)
    import SwiftUI

    extension View {
        /// A sheet's width as the design gives it, grown with the text as far as a form in it fills it (`widest`: how
        /// far one without a form goes) and the window it is on goes. Its height is what it holds, at most
        /// `AddMailboxSheet.maxHeight`.
        func sheetWidth(_ width: CGFloat, widest: CGFloat = SheetWidth.widestForm) -> some View {
            modifier(SheetWidth(width: width, widest: widest))
        }

        /// The height of a sheet that is as tall whatever it holds, grown with the text as far as its window goes.
        func sheetHeight(_ height: CGFloat) -> some View { modifier(SheetHeight(height: height)) }
    }

    struct SheetHeight: ViewModifier {
        let height: CGFloat
        @Environment(\.dynamicTypeSize) private var textSize
        @Environment(\.windowSize) private var window

        static func grown(_ height: CGFloat, at size: DynamicTypeSize, window: CGSize) -> CGFloat {
            min(TextSize.grown(height, at: size), AddMailboxSheet.maxHeight(window: window) ?? height)
        }

        func body(content: Content) -> some View {
            content.frame(height: Self.grown(height, at: textSize, window: window), alignment: .topLeading)
        }
    }

    struct SheetWidth: ViewModifier {
        let width: CGFloat
        var widest = Self.widestForm
        @Environment(\.dynamicTypeSize) private var textSize
        /// The window's size, which the presenter passes on.
        @Environment(\.windowSize) private var window

        /// The widest the system lays out a grouped form, its own margins with it: in a wider sheet its boxes would
        /// stand in the middle, the title and the buttons at the sides.
        nonisolated static let widestForm: CGFloat = 744

        static func grown(
            _ width: CGFloat, at size: DynamicTypeSize, window: CGSize, widest: CGFloat = widestForm
        ) -> CGFloat {
            let room = window.width > 0 ? min(widest, window.width - 48) : widest
            return max(width, min(TextSize.grown(width, at: size), room))
        }

        func body(content: Content) -> some View {
            content.frame(width: Self.grown(width, at: textSize, window: window, widest: widest), alignment: .leading)
        }
    }
#endif
