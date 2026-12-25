import AppKit
import SwiftUI
import Testing

@testable import UsualMailUI

/// A view in a window far off any screen, clicked through AppKit's own hit-testing, in the app's fonts, which the app
/// registers as it starts. The window has no title bar, since AppKit pulls one that has onto the screen, and says it is
/// key, as one clicked in is: a button in a window that isn't takes no first click.
@MainActor
final class ClickedWindow {
    let host: NSHostingView<AnyView>
    private let window: NSWindow

    init(_ view: some View, width: CGFloat, height: CGFloat) {
        Theme.registerFonts()
        let frame = NSRect(x: -4_000, y: -4_000, width: width, height: height)
        window = KeyWindow(contentRect: frame, styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        host = NSHostingView(rootView: AnyView(view))
        window.contentView = host
        window.makeKeyAndOrderFront(nil)
        host.layoutSubtreeIfNeeded()
    }

    /// A click `x` and `y` points from the view's top left.
    func click(_ x: CGFloat, _ y: CGFloat) throws {
        for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] { try mouse(type, x, y) }
    }

    /// One of the events of a click or a drag there.
    func mouse(_ type: NSEvent.EventType, _ x: CGFloat, _ y: CGFloat) throws {
        let point = host.convert(NSPoint(x: x, y: host.isFlipped ? y : host.bounds.height - y), to: nil)
        let event = try #require(
            NSEvent.mouseEvent(
                with: type, location: point, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1))
        window.sendEvent(event)
    }

    /// The AppKit views of a kind in it, in the order they are nested.
    func views<Kind: NSView>(_ kind: Kind.Type) -> [Kind] {
        func every(_ view: NSView) -> [Kind] { (view as? Kind).map { [$0] } ?? view.subviews.flatMap(every) }
        return every(host)
    }

    /// Where a view in it stands, from its top left.
    func frame(of view: NSView) -> CGRect { view.convert(view.bounds, to: host) }

    /// Makes it as large as what it shows asks to be, as the window of a sheet is.
    func fit() {
        window.setContentSize(host.fittingSize)
        host.layoutSubtreeIfNeeded()
    }

    /// How tall everything that scrolls in it is, seen or not.
    var scrolledHeight: CGFloat { views(NSScrollView.self).first?.documentView?.frame.height ?? 0 }

    func close() {
        window.contentView = nil
        window.close()
    }

    /// Key though the tests' process is never the active app.
    private final class KeyWindow: NSWindow {
        override var canBecomeKey: Bool { true }
        override var isKeyWindow: Bool { true }
    }
}

/// From its making to its `end()` the tests' process says it is the active app, which it never is: a red button
/// (`.destructive`) takes no click in one that isn't. Every other test running meanwhile is told so too, so it is only
/// for one that is asked for by name.
@MainActor
struct ActiveApp {
    private let method: Method
    private let before: IMP

    init() throws {
        method = try #require(class_getInstanceMethod(NSApplication.self, #selector(getter: NSApplication.isActive)))
        let yes: @convention(block) (AnyObject) -> Bool = { _ in true }
        before = method_setImplementation(method, imp_implementationWithBlock(yes))
    }

    func end() { method_setImplementation(method, before) }
}
