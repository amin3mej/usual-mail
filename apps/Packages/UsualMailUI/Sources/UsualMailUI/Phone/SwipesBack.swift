#if os(iOS)
    import SwiftUI

    /// On the iPhone, a page over a list goes back with a swipe in from the screen's left edge, as an open mail does
    /// (`ReadingStack`): it follows the finger off the card, and what it was opened from comes into focus once it has
    /// gone. VoiceOver's escape goes back too.
    struct SwipesBack: ViewModifier {
        let back: @MainActor () -> Void
        @State private var drag: CGFloat = 0

        func body(content: Content) -> some View {
            GeometryReader { geometry in
                let width = max(1, geometry.size.width)
                content
                    .opacity(1 - 0.5 * min(1, drag / width))
                    .offset(x: drag)
                    .gesture(
                        EdgePan { translation in
                            drag = EdgeBack.offset(for: translation)
                        } ended: { translation, velocity in
                            finish(translation: translation, velocity: velocity, width: width)
                        }
                    )
                    .accessibilityAction(.escape) { withAnimation(Motion.move) { back() } }
            }
        }

        private func finish(translation: CGFloat, velocity: CGFloat, width: CGFloat) {
            guard EdgeBack.commits(translation: translation, velocity: velocity, width: width) else {
                withAnimation(Motion.move) { drag = 0 }
                return
            }
            withAnimation(.easeOut(duration: 0.18)) {
                drag = width
            } completion: {
                withAnimation(Motion.move) { back() }
            }
        }
    }
#endif
