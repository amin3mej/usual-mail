import SwiftUI
import UsualMailKit

/// Opens the composer for a mail: a window of its own on the Mac, a sheet on the iPhone.
struct ComposeAction: Equatable {
    private let open: @MainActor (ComposeTarget) -> Void

    init(_ open: @escaping @MainActor (ComposeTarget) -> Void) {
        self.open = open
    }

    @MainActor
    func callAsFunction(_ target: ComposeTarget) { open(target) }

    /// Every one opens the same composer, so a new one changes nothing that shows.
    static func == (lhs: ComposeAction, rhs: ComposeAction) -> Bool { true }
}

extension EnvironmentValues {
    /// Set by the window where mail can be written (`MailStore.canWrite`). Nil, and nothing offers to write.
    @Entry var compose: ComposeAction? = nil
}

/// The composer's type: on the Mac the app's 12 points with a mail's words at 13; on the iPhone the 14 of its bars and
/// buttons (`ControlSize`), so writing looks like the rest of the app (the owner's words of 2026-12-28).
enum ComposeType {
    #if os(iOS)
        static let body: CGFloat = 14
        static let field: CGFloat = 14
        static let note: CGFloat = 12
        static let chip: CGFloat = 28
        static let row: CGFloat = 44
    #else
        static let body: CGFloat = 13
        static let field: CGFloat = 12
        static let note: CGFloat = 12
        static let chip: CGFloat = 22
        static let row: CGFloat = 34
    #endif
}

/// Which field of the composer has the keyboard.
enum ComposeFocus: Hashable, Sendable {
    case people(ComposeModel.Field)
    case subject
    case body
}

/// A company's colour (`Inbox.color`), so whom a mail goes out from is seen before it is read.
enum InboxTint {
    /// The colour itself, for the company's icon.
    static func ink(_ inbox: Inbox?) -> Color {
        inbox.flatMap { rgb($0.color) }.map { Color(hex: $0) } ?? Theme.icon
    }

    /// Pale, behind black words: over the composer's ground, fading (`ComposeGround`).
    static func band(_ inbox: Inbox?) -> Color {
        inbox == nil ? Color.black.opacity(0.04) : ink(inbox).opacity(0.14)
    }

    /// `#RRGGBB` as a number; nil for anything else.
    static func rgb(_ text: String) -> UInt32? {
        guard text.hasPrefix("#"), text.count == 7 else { return nil }
        return UInt32(text.dropFirst(), radix: 16)
    }
}

extension View {
    /// White with a hairline, as the page's own buttons are (`PaperButtonLabel`): what stands on the composer's ground.
    func paper(in shape: some InsettableShape, hovered: Bool = false) -> some View {
        background(Color.black.opacity(hovered ? 0.05 : 0), in: shape)
            .background(.white, in: shape)
            .overlay(shape.strokeBorder(Theme.hairline, lineWidth: 1))
    }
}

/// The composer's ground: the card's, with the company's colour at the top, fading under what is written.
struct ComposeGround: View {
    let inbox: Inbox?

    var body: some View {
        Theme.sheet
            .overlay(alignment: .top) {
                LinearGradient(
                    colors: [inbox == nil ? .clear : InboxTint.band(inbox), .clear], startPoint: .top, endPoint: .bottom
                )
                .frame(height: 160)
            }
            .animation(Motion.reveal, value: inbox?.id)
            .ignoresSafeArea()
    }
}

/// A line with something in its middle, whatever stands at its ends: as wide as the wider end leaves on both sides.
struct CentredLine: Layout {
    var spacing: CGFloat = 12

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let sizes = subviews.map { $0.sizeThatFits(.unspecified) }
        return CGSize(
            width: proposal.width ?? sizes.map(\.width).reduce(0, +) + 2 * spacing,
            height: proposal.height ?? sizes.map(\.height).max() ?? 0)
    }

    /// The first end, the middle, the last end.
    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        guard subviews.count == 3 else { return }
        let ends = max(subviews[0].sizeThatFits(.unspecified).width, subviews[2].sizeThatFits(.unspecified).width)
        let room = max(0, bounds.width - 2 * (ends + spacing))
        subviews[0].place(at: CGPoint(x: bounds.minX, y: bounds.midY), anchor: .leading, proposal: .unspecified)
        subviews[1].place(
            at: CGPoint(x: bounds.midX, y: bounds.midY), anchor: .center,
            proposal: ProposedViewSize(width: room, height: bounds.height))
        subviews[2].place(at: CGPoint(x: bounds.maxX, y: bounds.midY), anchor: .trailing, proposal: .unspecified)
    }
}
