#if DEBUG && os(macOS)
    import AppKit
    import SwiftUI
    import UsualMailKit

    /// `-UsualMailKeys "jj?"`: presses those keys once the lists are here, one after another, as events of the window's
    /// own, so what the keys do can be looked at on a Mac where nothing may drive the window.
    struct KeysAtLaunch: ViewModifier {
        @Environment(MailStore.self) private var store
        @State private var window: NSWindow?

        /// Between two keys: time enough for a list to scroll and a mail to open.
        static let pause: Duration = .milliseconds(500)

        func body(content: Content) -> some View {
            content
                .background(WindowFinder { window = $0 })
                .task(id: store.hasLoadedFromDisk && window != nil) {
                    guard store.hasLoadedFromDisk, let window, let keys = LaunchOptions.current.keys else { return }
                    for press in LaunchKeys.presses(keys) {
                        try? await Task.sleep(for: Self.pause)
                        guard !Task.isCancelled else { return }
                        if let event = press.event(in: window) { NSApp.postEvent(event, atStart: false) }
                    }
                }
        }
    }

    /// The keys the launch option names.
    enum LaunchKeys {
        struct Press: Equatable {
            /// Empty for a pause.
            let characters: String
            var shift = false
            var command = false

            @MainActor
            func event(in window: NSWindow) -> NSEvent? {
                guard !characters.isEmpty else { return nil }
                return NSEvent.keyEvent(
                    with: .keyDown, location: .zero,
                    modifierFlags: (shift ? NSEvent.ModifierFlags.shift : []).union(command ? .command : []),
                    timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil,
                    characters: characters, charactersIgnoringModifiers: characters, isARepeat: false, keyCode: 0)
            }
        }

        private static let named: [Substring: Int] = [
            "up": NSUpArrowFunctionKey, "down": NSDownArrowFunctionKey, "return": 0x0D, "esc": 0x1B, "space": 0x20,
            "home": NSHomeFunctionKey, "end": NSEndFunctionKey, "pageup": NSPageUpFunctionKey,
            "pagedown": NSPageDownFunctionKey,
        ]

        /// "jj return I" is J, J, Return and ⇧I, "sdown" ⇧↓ and "all" ⌘A; "wait" is a pause.
        static func presses(_ text: String) -> [Press] {
            text.split(separator: " ").flatMap { word -> [Press] in
                if word == "wait" { return [Press(characters: "")] }
                if word == "all" { return [Press(characters: "a", command: true)] }
                if word.first == "s", let press = presses(String(word.dropFirst())).first,
                    named[word.dropFirst()] != nil
                {
                    return [Press(characters: press.characters, shift: true)]
                }
                if let scalar = named[word].flatMap({ Unicode.Scalar(UInt32($0)) }) {
                    return [Press(characters: String(Character(scalar)))]
                }
                return word.map { Press(characters: String($0), shift: $0.isUppercase) }
            }
        }
    }

    private struct WindowFinder: NSViewRepresentable {
        let found: @MainActor (NSWindow) -> Void

        func makeNSView(context: Context) -> FinderView { FinderView(found: found) }
        func updateNSView(_ view: FinderView, context: Context) {}

        final class FinderView: NSView {
            let found: @MainActor (NSWindow) -> Void

            init(found: @escaping @MainActor (NSWindow) -> Void) {
                self.found = found
                super.init(frame: .zero)
            }

            required init?(coder: NSCoder) { nil }

            override func viewDidMoveToWindow() {
                super.viewDidMoveToWindow()
                guard let window else { return }
                Task { found(window) }
            }
        }
    }
#endif
