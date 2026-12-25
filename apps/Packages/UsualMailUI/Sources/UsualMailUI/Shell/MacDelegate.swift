#if os(macOS)
    import AppKit
    import UsualMailKit

    /// The Mac app's own. It stays open when its window closes, so that alerts keep coming, and before it quits it
    /// waits while the mails being written are saved.
    @MainActor
    public final class MacDelegate: NSObject, NSApplicationDelegate {
        /// The longest quitting waits for the server.
        static let patience: Duration = .seconds(6)

        public func applicationDidFinishLaunching(_ notification: Notification) {
            AlertDesk.shared.launched()
            MenuRefresh.start()
            NSWorkspace.shared.notificationCenter.addObserver(
                self, selector: #selector(woke), name: NSWorkspace.didWakeNotification, object: nil)
        }

        @objc private func woke() {
            AlertDesk.shared.woke()
        }

        /// The person came to the app: with all its windows closed, the mail window opens.
        public func applicationDidBecomeActive(_ notification: Notification) {
            if !NSApp.windows.contains(where: { $0.isVisible || $0.isMiniaturized }) { AlertDesk.shared.showWindow?() }
        }

        public func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }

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
