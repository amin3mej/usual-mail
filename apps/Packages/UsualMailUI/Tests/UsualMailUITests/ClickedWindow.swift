import AppKit
import SwiftUI
import Testing

/// A view in a window far off any screen, clicked through AppKit's own hit-testing. The window is key, as one clicked
/// in is: a button in a window that isn't takes no first click.
@MainActor
final class ClickedWindow {
    let host: NSHostingView<AnyView>
    private let window: NSWindow

    init(_ view: some View, width: CGFloat, height: CGFloat) {
        let frame = NSRect(x: -4_000, y: -4_000, width: width, height: height)
        window = NSWindow(contentRect: frame, styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        host = NSHostingView(rootView: AnyView(view))
        window.contentView = host
        window.makeKeyAndOrderFront(nil)
        host.layoutSubtreeIfNeeded()
    }

    /// A click `x` and `y` points from the view's top left.
    func click(_ x: CGFloat, _ y: CGFloat) throws {
        let point = host.convert(NSPoint(x: x, y: host.isFlipped ? y : host.bounds.height - y), to: nil)
        for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
            let event = try #require(
                NSEvent.mouseEvent(
                    with: type, location: point, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                    windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1))
            window.sendEvent(event)
        }
    }

    func close() {
        window.contentView = nil
        window.close()
    }
}
