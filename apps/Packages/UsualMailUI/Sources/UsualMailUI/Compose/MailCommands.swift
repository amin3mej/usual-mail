import SwiftUI
import UsualMailKit

/// What the menus can do in the window in front: the mail window gives them for the mail it has open, or the row its keys
/// are on, a composer's only writes another.
struct MailCommands {
    /// ⌘N. Nil where nothing can be written.
    var write: (@MainActor () -> Void)? = nil
    /// The answers that mail offers.
    var answers: [Answer] = []
    var answer: @MainActor (Answer) -> Void = { _ in }
    /// Saves a month's receipts and invoices. Nil where the server can't list them.
    var savePapers: (@MainActor () -> Void)? = nil
    /// Help's Keyboard Shortcuts. Nil where no keys are heard.
    var showKeys: (@MainActor () -> Void)? = nil
}

extension FocusedValues {
    @Entry var mailCommands: MailCommands?
}

#if os(macOS)
    /// The Mac's menus for mail: File's New Mail and a month's receipts, View's text sizes, Message with the answers to
    /// the mail in hand, and Help's list of the keys.
    public struct MailMenus: Commands {
        @FocusedValue(\.mailCommands) private var commands

        public init() {}

        public var body: some Commands {
            CommandGroup(replacing: .newItem) {
                Button("New Mail") { commands?.write?() }
                    .keyboardShortcut("n")
                    .disabled(commands?.write == nil)
            }
            CommandGroup(replacing: .importExport) {
                Button(PapersWords.menu) { commands?.savePapers?() }
                    .disabled(commands?.savePapers == nil)
            }
            CommandGroup(before: .toolbar) {
                TextSizeItems()
                Divider()
            }
            CommandMenu("Message") {
                item(.reply, "Reply", "r")
                item(.replyAll, "Reply All", "r", [.command, .shift])
                item(.forward, "Forward", "f", [.command, .shift])
            }
            CommandGroup(replacing: .help) {
                Button("Keyboard Shortcuts") { commands?.showKeys?() }
                    .disabled(commands?.showKeys == nil)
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
