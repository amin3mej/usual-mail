import SwiftUI

/// The one filled button, for the step a screen is there for (Pair, Sign in with Google): dark, its words white,
/// 32 points high. Faded while it can't be pressed; a small spinner while it works.
struct DarkButtonLabel: View {
    let title: String
    var busy = false
    var enabled = true
    @Environment(\.isControlHovered) private var hovered

    var body: some View {
        ButtonPill(title: title, busy: busy, fill: Theme.ink.opacity(enabled ? (hovered ? 0.8 : 1) : 0.3))
            .foregroundStyle(.white)
    }
}

/// What the dark and the light button share: their words, a small spinner before them while they work, on a capsule 32
/// points high. At the accessibility sizes the words may take more lines, the capsule's ends then a box's corners.
struct ButtonPill: View {
    let title: String
    let busy: Bool
    let fill: Color
    var rule = Color.clear
    @Grown private var height: CGFloat = 32
    /// Above and below the words: one line has more of the height anyway.
    @Grown private var margin: CGFloat = 6

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: height / 2)
        HStack(spacing: 6) {
            if busy { ProgressView().controlSize(.mini) }
            Text(title)
                .sans(12, weight: .medium)
                .wholeLine()
                .multilineTextAlignment(.center)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, margin)
        .frame(minHeight: height)
        // The frame alone takes less than its words need where it is offered less.
        .fixedSize(horizontal: false, vertical: true)
        .background(fill, in: shape)
        .overlay { shape.strokeBorder(rule) }
    }
}
