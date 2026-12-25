import SwiftUI

/// Lays its views out as words are: side by side, and on the next line when a line has no more room. With `fillsLast`
/// the last one, a text field after its chips, takes the rest of its line, or a line of its own when less than
/// `leastLast` is left. `trailing` lines end at the right, as a sheet's buttons do.
struct FlowLayout: Layout {
    static let lineSpacing: CGFloat = 6
    var spacing: CGFloat = 6
    var fillsLast = false
    var leastLast: CGFloat = 120
    var trailing = false

    struct Arrangement: Equatable {
        var frames: [CGRect] = []
        var size: CGSize = .zero
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = proposal.width ?? .infinity
        return arrange(subviews.map { size(of: $0, in: width) }, width: width).size
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let frames = arrange(subviews.map { size(of: $0, in: bounds.width) }, width: bounds.width).frames
        for (subview, frame) in zip(subviews, frames) {
            subview.place(
                at: CGPoint(x: bounds.minX + frame.minX, y: bounds.minY + frame.midY), anchor: .leading,
                proposal: ProposedViewSize(width: frame.width, height: frame.height))
        }
    }

    /// As wide as it likes to be in `width`, and as tall as that makes it: words may take several lines.
    private func size(of subview: LayoutSubview, in width: CGFloat) -> CGSize {
        let own = min(subview.sizeThatFits(.unspecified).width, width)
        return CGSize(width: own, height: subview.sizeThatFits(ProposedViewSize(width: own, height: nil)).height)
    }

    /// Where views of `sizes` go in `width`. Each line is as tall as its tallest, the others in its middle; none is
    /// wider than the whole.
    func arrange(_ sizes: [CGSize], width: CGFloat) -> Arrangement {
        var result = Arrangement()
        var line: [Int] = []
        var x: CGFloat = 0
        var y: CGFloat = 0
        var widest: CGFloat = 0
        func close() {
            let height = line.map { result.frames[$0].height }.max() ?? 0
            let left = trailing && width.isFinite ? width - (x - spacing) : 0
            for index in line {
                result.frames[index].origin.x += left
                result.frames[index].origin.y = y + (height - result.frames[index].height) / 2
            }
            widest = max(widest, x - spacing + left)
            y += height + Self.lineSpacing
            x = 0
            line = []
        }
        for (index, size) in sizes.enumerated() {
            let fills = fillsLast && index == sizes.count - 1 && width.isFinite
            var own = min(fills ? leastLast : size.width, width)
            if !line.isEmpty, x + own > width { close() }
            if fills { own = width - x }
            result.frames.append(CGRect(x: x, y: 0, width: own, height: size.height))
            line.append(index)
            x += own + spacing
        }
        if !line.isEmpty { close() }
        result.size = CGSize(width: max(0, widest), height: max(0, y - Self.lineSpacing))
        return result
    }
}
