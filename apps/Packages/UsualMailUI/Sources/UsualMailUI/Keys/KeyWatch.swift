#if os(macOS)
    import AppKit
    import SwiftUI

    /// Hears the keys pressed in its window before anything in it does, except while a text field is being edited or
    /// something is open over the window (a sheet, a menu, a popover). `hear` says whether a key was for it; one that
    /// wasn't goes on as if this weren't there. `touched` says that a hand scrolls or clicks, which takes over from
    /// whatever a key set going.
    struct KeyWatch: NSViewRepresentable {
        let hear: @MainActor (PressedKey, NSWindow) -> Bool
        let touched: @MainActor (NSWindow) -> Void

        func makeNSView(context: Context) -> KeyWatchView {
            let view = KeyWatchView()
            updateNSView(view, context: context)
            return view
        }

        func updateNSView(_ view: KeyWatchView, context: Context) {
            view.hear = hear
            view.touched = touched
        }
    }

    final class KeyWatchView: NSView {
        var hear: @MainActor (PressedKey, NSWindow) -> Bool = { _, _ in false }
        var touched: @MainActor (NSWindow) -> Void = { _ in }
        private var monitor: Any?

        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        override func viewWillMove(toWindow window: NSWindow?) {
            super.viewWillMove(toWindow: window)
            guard window == nil, let monitor else { return }
            NSEvent.removeMonitor(monitor)
            self.monitor = nil
        }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            guard window != nil, monitor == nil else { return }
            // AppKit calls a local monitor on the main thread, with events that aren't Sendable.
            monitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .scrollWheel, .leftMouseDown]) {
                [weak self] event in
                nonisolated(unsafe) let event = event
                nonisolated(unsafe) var result: NSEvent? = event
                MainActor.assumeIsolated {
                    if self?.takes(event) == true { result = nil }
                }
                return result
            }
        }

        /// Whether the window has a use for the key; nothing else hears of it then.
        func takes(_ event: NSEvent) -> Bool {
            guard let window, event.window === window else { return false }
            guard event.type == .keyDown else {
                // Not the glide after a finger has left the trackpad: a key pressed since then goes first.
                if event.type != .scrollWheel || event.momentumPhase.isEmpty { touched(window) }
                return false
            }
            guard Self.isFree(window), let press = PressedKey(event) else { return false }
            // The focused control's own, for people who go from control to control by Tab.
            if press.key == .space, NSApp.isFullKeyboardAccessEnabled { return false }
            return hear(press, window)
        }

        /// Whether a key pressed in the window is typed into nothing and shown over by nothing.
        static func isFree(_ window: NSWindow) -> Bool {
            if let text = window.firstResponder as? NSTextView, text.isEditable { return false }
            // In full screen AppKit keeps the window's title bar in a window of its own, over it.
            let bar = window.standardWindowButton(.closeButton)?.window
            let over = window.childWindows?.contains { $0.isVisible && $0 !== bar } ?? false
            return window.attachedSheet == nil && !over
        }
    }

    extension PressedKey {
        /// Nil for a key with ⌘ or ⌃, which are the menus' but for ⌘A, and for one that types nothing the window knows.
        init?(_ event: NSEvent) {
            let flags = event.modifierFlags
            repeats = event.isARepeat
            if flags.intersection([.command, .control, .option, .shift]) == .command, event.specialKey == nil,
                Self.letter(event) == "a"
            {
                key = .all
                return
            }
            guard flags.isDisjoint(with: [.command, .control]) else { return nil }
            shift = flags.contains(.shift)
            // A sign is matched by what is typed: on a British keyboard # is ⌥3.
            if let typed = event.characters?.first, MailKey.signCharacters.contains(typed) {
                key = .types(typed)
                return
            }
            guard !flags.contains(.option) else { return nil }
            switch event.specialKey {
            case .upArrow: key = .up
            case .downArrow: key = .down
            case .pageUp: key = .pageUp
            case .pageDown: key = .pageDown
            case .home: key = .home
            case .end: key = .end
            case .carriageReturn, .enter, .newline: key = .return
            case nil:
                guard let character = Self.letter(event) else { return nil }
                switch character {
                case " ": key = .space
                case "\u{1b}": key = .escape
                default: key = .types(character)
                }
            // Tab, Delete, the function keys.
            default: return nil
            }
        }

        /// The letter on the key; on a keyboard of another script, the one the key has for the menus' shortcuts.
        private static func letter(_ event: NSEvent) -> Character? {
            let typed = event.charactersIgnoringModifiers?.lowercased().first
            if let typed, typed.isASCII { return typed }
            return event.characters(byApplyingModifiers: .command)?.lowercased().first ?? typed
        }
    }
#endif
