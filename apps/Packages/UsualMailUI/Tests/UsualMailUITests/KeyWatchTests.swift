import SwiftUI
import Testing

@testable import UsualMailUI

#if os(macOS)
    import AppKit

    /// The keys as the Mac sends them (`PressedKey(_:)`), and when the window listens for them (`KeyWatch`).
    @MainActor
    @Suite(.serialized)
    struct KeyWatchTests {
        private static func event(
            _ characters: String, plain: String? = nil, _ flags: NSEvent.ModifierFlags = [], repeats: Bool = false,
            code: UInt16 = 0, in window: NSWindow? = nil
        ) -> NSEvent {
            NSEvent.keyEvent(
                with: .keyDown, location: .zero, modifierFlags: flags,
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window?.windowNumber ?? 0, context: nil,
                characters: characters, charactersIgnoringModifiers: plain ?? characters, isARepeat: repeats,
                keyCode: code)!
        }

        private func press(
            _ characters: String, plain: String? = nil, _ flags: NSEvent.ModifierFlags = [], repeats: Bool = false
        ) -> PressedKey? {
            PressedKey(Self.event(characters, plain: plain, flags, repeats: repeats))
        }

        private static func character(_ key: Int) -> String {
            String(Character(Unicode.Scalar(UInt32(key))!))
        }

        // MARK: What was pressed

        @Test func aLetterIsItselfWithOrWithoutShift() {
            #expect(press("e") == PressedKey(key: .types("e")))
            #expect(press("E", .shift) == PressedKey(key: .types("e"), shift: true))
            // Caps Lock is no Shift: the letters go on working.
            #expect(press("E", .capsLock) == PressedKey(key: .types("e")))
            #expect(press("j", repeats: true) == PressedKey(key: .types("j"), repeats: true))
        }

        @Test func theMenusKeysAreTheirs() {
            #expect(press("e", .command) == nil)
            #expect(press("R", [.command, .shift]) == nil)
            #expect(press("\u{05}", plain: "e", .control) == nil)
            #expect(press(Self.character(NSDownArrowFunctionKey), [.command, .numericPad, .function]) == nil)
            // ⌥ types another character.
            #expect(press("´", plain: "e", .option) == nil)
        }

        /// ⌘A is heard, for a list's rows; ⌘A with another key held isn't.
        @Test func commandAIsTheLists() {
            #expect(press("a", .command) == PressedKey(key: .all))
            #expect(press("a", [.command, .capsLock]) == PressedKey(key: .all))
            #expect(press("a", .command, repeats: true)?.repeats == true)
            let others: [NSEvent.ModifierFlags] = [.shift, .option, .control]
            for other in others { #expect(press("a", [.command, other]) == nil) }
        }

        /// Wherever a keyboard has them: # is ⇧3 on an American one and ⌥3 on a British one.
        @Test func aSignIsWhatItTypes() {
            #expect(press("#", plain: "#", .shift)?.key == .types("#"))
            #expect(press("#", plain: "3", .option)?.key == .types("#"))
            #expect(press("?", plain: "?", .shift)?.key == .types("?"))
            #expect(press("/", plain: "/")?.key == .types("/"))
            #expect(press("/", plain: "/", .shift)?.key == .types("/"), "⇧7 on a German one")
            #expect(press("3", .option) == nil)
        }

        @Test func theKeysThatTypeNothing() {
            let pad: NSEvent.ModifierFlags = [.numericPad, .function]
            let expected: [(Int, PressedKey.Key)] = [
                (NSUpArrowFunctionKey, .up), (NSDownArrowFunctionKey, .down), (NSPageUpFunctionKey, .pageUp),
                (NSPageDownFunctionKey, .pageDown), (NSHomeFunctionKey, .home), (NSEndFunctionKey, .end),
            ]
            for (code, key) in expected { #expect(press(Self.character(code), pad)?.key == key) }
            #expect(press("\r")?.key == .return)
            #expect(press("\u{3}", .numericPad)?.key == .return, "the number pad's Enter")
            #expect(press("\u{1b}")?.key == .escape)
            #expect(press(" ") == PressedKey(key: .space))
            #expect(press(" ", .shift) == PressedKey(key: .space, shift: true))
            #expect(
                press(Self.character(NSDownArrowFunctionKey), pad.union(.shift)) == PressedKey(key: .down, shift: true))
            // And these are nobody's here, whatever letter the keyboard would give their code.
            for code in [NSLeftArrowFunctionKey, NSF5FunctionKey, NSDeleteFunctionKey] {
                #expect(press(Self.character(code), pad) == nil)
            }
            #expect(press("\t") == nil && press("\u{7f}") == nil)
        }

        /// Someone writing Russian or Persian sorts with the same keys: the letter is the one their keyboard gives the
        /// menus' shortcuts.
        @Test func onAKeyboardOfAnotherScriptTheKeysAreTheSame() throws {
            let event = Self.event("у", code: 14)
            let letter = try #require(event.characters(byApplyingModifiers: .command)?.lowercased().first)
            try #require(letter.isASCII)
            #expect(PressedKey(event)?.key == .types(letter))
        }

        // MARK: When the window listens

        private func window() -> NSWindow {
            let window = NSWindow(
                contentRect: CGRect(x: -4_000, y: -4_000, width: 300, height: 300), styleMask: [.borderless],
                backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            return window
        }

        @Test func notWhileTheyTypeOrWithSomethingOpenOverIt() throws {
            let window = window()
            defer { window.close() }
            #expect(KeyWatchView.isFree(window))
            let text = NSTextView(frame: CGRect(x: 0, y: 0, width: 100, height: 100))
            window.contentView?.addSubview(text)
            #expect(window.makeFirstResponder(text))
            #expect(!KeyWatchView.isFree(window), "a field is being edited")
            // A mail's text is selected in one that isn't.
            text.isEditable = false
            #expect(KeyWatchView.isFree(window))

            let menu = self.window()
            defer { menu.close() }
            window.addChildWindow(menu, ordered: .above)
            #expect(KeyWatchView.isFree(window), "one that doesn't show is over nothing")
            window.orderFrontRegardless()
            menu.orderFrontRegardless()
            #expect(!KeyWatchView.isFree(window), "a popover or a tooltip's window")
            menu.orderOut(nil)
            #expect(KeyWatchView.isFree(window))
        }

        /// Its title bar's buttons are in a window of their own, over it, as AppKit has them in full screen.
        private final class FullScreenWindow: NSWindow {
            let bar = NSWindow(
                contentRect: CGRect(x: -4_000, y: -4_000, width: 300, height: 30), styleMask: [.titled, .closable],
                backing: .buffered, defer: false)

            override func standardWindowButton(_ button: NSWindow.ButtonType) -> NSButton? {
                bar.standardWindowButton(button)
            }
        }

        @Test func inFullScreenItsOwnTitleBarIsNothingOverIt() {
            let window = FullScreenWindow(
                contentRect: CGRect(x: -4_000, y: -4_000, width: 300, height: 300), styleMask: [.borderless],
                backing: .buffered, defer: false)
            let menu = self.window()
            [window, window.bar].forEach { $0.isReleasedWhenClosed = false }
            defer { [menu, window.bar, window].forEach { $0.close() } }
            window.addChildWindow(window.bar, ordered: .above)
            [window, window.bar].forEach { $0.orderFrontRegardless() }
            #expect(window.bar.isVisible && KeyWatchView.isFree(window))
            window.addChildWindow(menu, ordered: .above)
            menu.orderFrontRegardless()
            #expect(!KeyWatchView.isFree(window), "a menu is, there too")
        }

        /// A wheel, or a finger on the trackpad; `momentum` is how far the glide after it is.
        private static func wheel(_ momentum: CGMomentumScrollPhase = .none, in window: NSWindow) throws -> NSEvent {
            let event = try #require(
                CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 1, wheel1: -20, wheel2: 0, wheel3: 0))
            event.setIntegerValueField(.scrollWheelEventMomentumPhase, value: Int64(momentum.rawValue))
            event.setIntegerValueField(CGEventField(rawValue: 51)!, value: Int64(window.windowNumber))
            return try #require(NSEvent(cgEvent: event))
        }

        @Test func aHandTakesOverAndHasItsScrollAndItsClick() throws {
            let (window, other) = (window(), window())
            defer { [window, other].forEach { $0.close() } }
            [window, other].forEach { $0.orderFrontRegardless() }
            var touches = 0
            let view = KeyWatchView()
            view.touched = { _ in touches += 1 }
            window.contentView?.addSubview(view)
            let scroll = try Self.wheel(in: window)
            try #require(scroll.window === window)
            #expect(!view.takes(scroll) && touches == 1, "it goes on to the page")
            #expect(try !view.takes(Self.wheel(.continuous, in: window)) && touches == 1, "a glide is no hand")
            #expect(try !view.takes(Self.wheel(in: other)) && touches == 1)
            let click = try #require(
                NSEvent.mouseEvent(
                    with: .leftMouseDown, location: .zero, modifierFlags: [],
                    timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil,
                    eventNumber: 1, clickCount: 1, pressure: 1))
            #expect(!view.takes(click) && touches == 2)
            // And through the app's own events.
            NSApplication.shared.sendEvent(scroll)
            #expect(touches == 3)
        }

        @Test func itTakesItsOwnWindowsKeysAndLeavesTheRest() throws {
            let app = NSApplication.shared
            let (window, other) = (window(), window())
            defer { [window, other].forEach { $0.close() } }
            [window, other].forEach { $0.orderFrontRegardless() }
            var heard: [PressedKey.Key] = []
            let view = KeyWatchView()
            view.hear = { press, from in
                #expect(from === window)
                heard.append(press.key)
                return press.key == .types("j")
            }
            window.contentView?.addSubview(view)
            app.sendEvent(Self.event("j", in: window))
            #expect(heard == [.types("j")])
            app.sendEvent(Self.event("j", in: other))
            app.sendEvent(Self.event("j", .command, in: window))
            #expect(heard.count == 1)
            // One it has no use for goes on, as if it weren't there.
            #expect(view.takes(Self.event("j", in: window)))
            #expect(!view.takes(Self.event("x", in: window)))
            #expect(!view.takes(Self.event("j", in: other)))
            #expect(!view.takes(Self.event("j", .command, in: window)))
            #expect(heard == [.types("j"), .types("j"), .types("x")])
            // While something is being typed, all of it is the field's.
            let text = NSTextView(frame: CGRect(x: 0, y: 0, width: 100, height: 100))
            window.contentView?.addSubview(text)
            #expect(window.makeFirstResponder(text))
            #expect(!view.takes(Self.event("j", in: window)))
            #expect(window.makeFirstResponder(nil))
            // Off the window, it hears nothing; back in it, each key once.
            view.removeFromSuperview()
            app.sendEvent(Self.event("x", in: window))
            #expect(heard.count == 3)
            window.contentView?.addSubview(view)
            app.sendEvent(Self.event("x", in: window))
            #expect(heard.count == 4)
        }
    }
#endif
