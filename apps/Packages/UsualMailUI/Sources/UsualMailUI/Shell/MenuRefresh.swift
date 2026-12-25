#if os(macOS)
    import AppKit

    /// Keeps the menus' shortcuts true. SwiftUI brings a menu's items up to date when the menu opens, not when what
    /// they follow changes: in a freshly opened app ⌘N found "New Mail" greyed out, as it was before the mail had
    /// loaded, and did nothing until File had been opened once (seen 2026-12-24). So the menus catch up before each key
    /// pressed with ⌘.
    @MainActor
    enum MenuRefresh {
        private static var monitor: Any?

        static func start() {
            guard monitor == nil else { return }
            monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
                // AppKit calls a local monitor on the main thread.
                if event.modifierFlags.contains(.command) { MainActor.assumeIsolated { catchUp(NSApp.mainMenu) } }
                return event
            }
        }

        /// Tells each menu of the bar what it is told as it opens.
        static func catchUp(_ bar: NSMenu?) {
            for menu in (bar?.items ?? []).compactMap(\.submenu) { menu.delegate?.menuNeedsUpdate?(menu) }
        }
    }
#endif
