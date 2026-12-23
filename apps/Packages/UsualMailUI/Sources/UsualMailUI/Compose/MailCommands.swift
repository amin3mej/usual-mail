import SwiftUI
import UsualMailKit

/// What the menus can do in the window in front: the mail window gives them for the mail it has open, a composer's only
/// writes another.
struct MailCommands {
    /// ⌘N. Nil where nothing can be written.
    var write: (@MainActor () -> Void)? = nil
    /// The answers the open mail offers.
    var answers: [Answer] = []
    var answer: @MainActor (Answer) -> Void = { _ in }
}

extension FocusedValues {
    @Entry var mailCommands: MailCommands?
}

#if os(macOS)
    /// The Mac's menus for mail: File's New Mail, and Message with the answers to the open mail.
    public struct MailMenus: Commands {
        @FocusedValue(\.mailCommands) private var commands

        public init() {}

        public var body: some Commands {
            CommandGroup(replacing: .newItem) {
                Button("New Mail") { commands?.write?() }
                    .keyboardShortcut("n")
                    .disabled(commands?.write == nil)
            }
            CommandMenu("Message") {
                item(.reply, "Reply", "r")
                item(.replyAll, "Reply All", "r", [.command, .shift])
                item(.forward, "Forward", "f", [.command, .shift])
            }
        }

        private func item(
            _ answer: Answer, _ title: String, _ key: KeyEquivalent, _ modifiers: EventModifiers = .command
        ) -> some View {
            Button(title) { commands?.answer(answer) }
                .keyboardShortcut(key, modifiers: modifiers)
                .disabled(commands?.answers.contains(answer) != true)
        }
    }
#endif
