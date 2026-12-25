import AppKit
import SwiftUI

@testable import UsualMailUI

/// One pixel's colour, 0 to 255 a channel.
struct Pixel {
    let red: Int
    let green: Int
    let blue: Int

    /// Its luminance in levels, 0 to 255 (Rec. 709's weights).
    var luma: Double {
        0.2126 * Double(red) + 0.7152 * Double(green) + 0.0722 * Double(blue)
    }

    /// Its relative luminance, 0 to 1, as contrast ratios take it (WCAG).
    var luminance: Double {
        func linear(_ channel: Int) -> Double {
            let value = Double(channel) / 255
            return value <= 0.04045 ? value / 12.92 : pow((value + 0.055) / 1.055, 2.4)
        }
        return 0.2126 * linear(red) + 0.7152 * linear(green) + 0.0722 * linear(blue)
    }
}

/// A view drawn offscreen at twice its size in the app's fonts, read pixel by pixel, in points from its top left. Glass is drawn flat, in
/// its tint, without the lens; of a window, not at all.
@MainActor
struct Picture {
    static let scale: CGFloat = 2
    private let width: Int
    private let height: Int
    private let data: [UInt8]

    struct NotDrawn: Error {}

    init(of view: some View) throws {
        Theme.registerFonts()
        // The renderer draws glass (flat, in its tint, without the lens) only once SwiftUI has set up its AppKit
        // hosting in this process; before that, none at all. A hosting view that is never shown is enough.
        _ = NSHostingView(rootView: EmptyView())
        let renderer = ImageRenderer(content: view)
        renderer.scale = Self.scale
        guard let image = renderer.cgImage else { throw NotDrawn() }
        try self.init(image, width: image.width, height: image.height)
    }

    /// What a window shows now, on white, with the system's forms and controls, which the renderer leaves out.
    init(_ window: ClickedWindow) throws {
        let host = window.host
        guard let drawn = host.bitmapImageRepForCachingDisplay(in: host.bounds) else { throw NotDrawn() }
        host.cacheDisplay(in: host.bounds, to: drawn)
        guard let image = drawn.cgImage else { throw NotDrawn() }
        try self.init(
            image, width: Int(host.bounds.width * Self.scale), height: Int(host.bounds.height * Self.scale),
            onWhite: true)
    }

    private init(_ image: CGImage, width: Int, height: Int, onWhite: Bool = false) throws {
        guard let space = CGColorSpace(name: CGColorSpace.sRGB) else { throw NotDrawn() }
        var data = [UInt8](repeating: 0, count: width * height * 4)
        let drawn = data.withUnsafeMutableBytes { bytes in
            guard
                let context = CGContext(
                    data: bytes.baseAddress, width: width, height: height, bitsPerComponent: 8,
                    bytesPerRow: width * 4, space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
            else { return false }
            let whole = CGRect(x: 0, y: 0, width: width, height: height)
            if onWhite {
                context.setFillColor(CGColor(gray: 1, alpha: 1))
                context.fill(whole)
            }
            context.draw(image, in: whole)
            return true
        }
        guard drawn else { throw NotDrawn() }
        self.width = width
        self.height = height
        self.data = data
    }

    var bounds: CGRect {
        CGRect(x: 0, y: 0, width: CGFloat(width) / Self.scale, height: CGFloat(height) / Self.scale)
    }

    /// How many pixels are another colour than in `other`, a picture as large.
    func differences(from other: Picture) -> Int {
        guard width == other.width, height == other.height else { return width * height }
        return stride(from: 0, to: data.count, by: 4).count { data[$0..<($0 + 4)] != other.data[$0..<($0 + 4)] }
    }

    /// The box around the dark pixels in `rect`, words' ink above all. Nil without any.
    func ink(in rect: CGRect? = nil, darker level: Double = 150) -> CGRect? {
        lines(in: rect ?? bounds, darker: level, gap: .infinity).first
    }

    /// The dark pixels in `rect` as the lines they stand in, from the top: a box around each, `gap` points of nothing
    /// dark between two.
    func lines(in rect: CGRect? = nil, darker level: Double = 150, gap: CGFloat = 2) -> [CGRect] {
        boxes(in: rect, darker: level) { lines, row in
            guard let above = lines.last, row.minY - above.maxY < gap else { return lines.append(row) }
            lines[lines.count - 1] = above.union(row)
        }
    }

    /// The same as what stands beside each other, from the left: two words of a line are one, `gap` points or more of
    /// nothing dark between two that aren't.
    func parts(in rect: CGRect? = nil, darker level: Double = 150, gap: CGFloat = 12) -> [CGRect] {
        boxes(in: rect, darker: level, byColumns: true) { parts, column in
            guard let before = parts.last, column.minX - before.maxX < gap else { return parts.append(column) }
            parts[parts.count - 1] = before.union(column)
        }
    }

    /// The box around the dark pixels in each row of `rect`, or each column, from the top or the left, those without
    /// any left out.
    private func boxes(
        in rect: CGRect?, darker level: Double, byColumns: Bool = false, add: (inout [CGRect], CGRect) -> Void
    ) -> [CGRect] {
        let area = (rect ?? bounds).intersection(bounds).applying(.init(scaleX: Self.scale, y: Self.scale)).integral
        let (rows, columns) = (Int(area.minY)..<Int(area.maxY), Int(area.minX)..<Int(area.maxX))
        func isDark(_ x: Int, _ y: Int) -> Bool {
            let i = (y * width + x) * 4
            return data[i + 3] > 0
                && Pixel(red: Int(data[i]), green: Int(data[i + 1]), blue: Int(data[i + 2])).luma < level
        }
        var boxes: [CGRect] = []
        for line in byColumns ? columns : rows {
            let dark = (byColumns ? rows : columns).filter { byColumns ? isDark(line, $0) : isDark($0, line) }
            guard let first = dark.first, let last = dark.last else { continue }
            let box = CGRect(
                x: byColumns ? line : first, y: byColumns ? first : line, width: byColumns ? 1 : last - first + 1,
                height: byColumns ? last - first + 1 : 1)
            add(&boxes, box.applying(.init(scaleX: 1 / Self.scale, y: 1 / Self.scale)))
        }
        return boxes
    }

    /// How many pixels in `rect`, and `inside` a shape there, match.
    func count(
        in rect: CGRect, inside: (CGPoint) -> Bool = { _ in true }, where matches: (Pixel) -> Bool
    ) -> Int {
        pixels(in: rect, inside: inside).filter(matches).count
    }

    /// The pixels in `rect`, and `inside` a shape there, row by row.
    func pixels(in rect: CGRect, inside: (CGPoint) -> Bool = { _ in true }) -> [Pixel] {
        let pixels = rect.applying(CGAffineTransform(scaleX: Self.scale, y: Self.scale)).integral
        var found: [Pixel] = []
        for y in max(0, Int(pixels.minY))..<min(height, Int(pixels.maxY)) {
            for x in max(0, Int(pixels.minX))..<min(width, Int(pixels.maxX)) {
                let point = CGPoint(x: (CGFloat(x) + 0.5) / Self.scale, y: (CGFloat(y) + 0.5) / Self.scale)
                guard inside(point) else { continue }
                let i = (y * width + x) * 4
                found.append(Pixel(red: Int(data[i]), green: Int(data[i + 1]), blue: Int(data[i + 2])))
            }
        }
        return found
    }
}
