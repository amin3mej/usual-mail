#if os(macOS)
    import AppKit
    import SwiftUI
    import UsualMailKit

    /// The Mac's composer: a window of its own for each mail, beside the mail window, so the mail being answered stays
    /// in sight. The app's second scene (`UsualMailApp`).
    public struct ComposeWindow: View {
        public static let id = "compose"
        public static let size = CGSize(width: 640, height: 620)
        public static let leastSize = CGSize(width: 460, height: 420)

        let target: ComposeTarget?
        @Environment(\.dismissWindow) private var dismissWindow
        @Environment(\.openWindow) private var openWindow
        private var desk: ComposeDesk { .shared }

        public init(target: ComposeTarget?) {
            self.target = target
        }

        public var body: some View {
            Group {
                if let target {
                    ComposeHost(target: target) {
                        dismissWindow(id: Self.id, value: target)
                    } reopen: { target in
                        openWindow(id: Self.id, value: target)
                    }
                    .navigationTitle(Self.title(target))
                    .environment(\.senderPictures, desk.store?.senderPictures)
                } else {
                    // Nothing to write: a window the system brought back without its mail.
                    Color.white.onAppear { dismissWindow(id: Self.id) }
                }
            }
            .frame(minWidth: Self.leastSize.width, minHeight: Self.leastSize.height)
            .ignoresSafeArea()
            // ⌘N writes another.
            .focusedSceneValue(
                \.mailCommands,
                MailCommands(write: { openWindow(id: Self.id, value: ComposeTarget.new()) }))
        }

        /// Its name in the Window menu.
        static func title(_ target: ComposeTarget) -> String {
            switch target.kind {
            case .new: "New mail"
            case .reply, .replyAll: "Reply"
            case .forward: "Forward"
            case .draft: "Draft"
            }
        }
    }

    /// Asks the app to wait while the mails being written are saved, before it quits.
    @MainActor
    public final class AppQuitting: NSObject, NSApplicationDelegate {
        /// The longest quitting waits for the server.
        static let patience: Duration = .seconds(6)

        public func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
            guard let store = ComposeDesk.shared.store, store.hasUnsavedMail else { return .terminateNow }
            Task {
                let saved = await Self.save(store)
                sender.reply(toApplicationShouldTerminate: saved || Self.quitsAnyway())
            }
            return .terminateLater
        }

        /// Saves every open mail, giving up after `patience`.
        static func save(_ store: MailStore) async -> Bool {
            await withTaskGroup(of: Bool.self) { group in
                group.addTask { await store.saveOpenMail() }
                group.addTask {
                    try? await Task.sleep(for: patience)
                    return false
                }
                let first = await group.next() ?? false
                group.cancelAll()
                return first
            }
        }

        /// Quit and lose what isn't saved, or go back to it.
        private static func quitsAnyway() -> Bool {
            let alert = NSAlert()
            alert.messageText = "A mail you are writing isn't saved"
            alert.informativeText = "Your server can't be reached. What you wrote is lost if you quit now."
            alert.addButton(withTitle: "Keep writing")
            alert.addButton(withTitle: "Quit").hasDestructiveAction = true
            return alert.runModal() == .alertSecondButtonReturn
        }
    }
#endif
