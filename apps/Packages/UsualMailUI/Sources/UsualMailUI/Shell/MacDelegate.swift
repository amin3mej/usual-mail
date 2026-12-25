#if os(macOS)
    import AppKit
    import UsualMailKit

    /// The Mac app's own. It stays open when its window closes, so that alerts keep coming, and before it quits it
    /// waits while the mails being written are saved and those being sent go out.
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
            guard let store = ComposeDesk.shared.store, store.unsavedMail != nil else { return .terminateNow }
            Task {
                let saved = await Self.save(store)
                sender.reply(toApplicationShouldTerminate: saved || Self.quitsAnyway(store.unsavedMail))
            }
            return .terminateLater
        }

        /// Finishes every open mail, giving up after `patience`. What still goes on then isn't waited for: a server that
        /// doesn't answer would keep the app from quitting for as long as each request waits.
        static func save(_ store: MailStore, patience: Duration = patience) async -> Bool {
            let (answers, answer) = AsyncStream.makeStream(of: Bool.self)
            Task { answer.yield(await store.saveOpenMail()) }
            let limit = Task {
                try? await Task.sleep(for: patience)
                answer.yield(false)
            }
            defer { limit.cancel() }
            for await first in answers { return first }
            return false
        }

        /// Quit and lose what isn't saved, or go back to it.
        private static func quitsAnyway(_ unsaved: UnsavedMail?) -> Bool {
            let words = words(unsaved)
            let alert = NSAlert()
            alert.messageText = words.title
            alert.informativeText = words.detail
            alert.addButton(withTitle: words.stay)
            alert.addButton(withTitle: "Quit").hasDestructiveAction = true
            return alert.runModal() == .alertSecondButtonReturn
        }

        /// What the question before quitting says. `unsaved` is nil once everything is on the server, for a mail that came
        /// back instead of going out.
        static func words(_ unsaved: UnsavedMail?) -> (title: String, detail: String, stay: String) {
            switch unsaved {
            case .unsent:
                (
                    "A mail hasn't gone out yet",
                    "It is still on its way to your server. If you quit now, it may stay a draft.", "Wait"
                )
            case .words:
                (
                    "A mail you are writing isn't saved",
                    "Your server didn't answer. What you wrote is lost if you quit now.", "Keep writing"
                )
            case .files:
                (
                    "A file isn't on your mail yet",
                    "It is still going to your server. If you quit now, it is left out.", "Wait"
                )
            case nil: ("A mail didn't go out", "It is kept as a draft.", "Keep writing")
            }
        }
    }
#endif
