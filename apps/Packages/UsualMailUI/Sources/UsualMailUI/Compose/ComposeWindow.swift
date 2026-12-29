#if os(macOS)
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
                    Theme.sheet.onAppear { dismissWindow(id: Self.id) }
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

    /// The Mac's window for answering one by one (`ReplySession`), which `ComposeDesk` holds: the app's third scene. Taller
    /// than a composer, as the mail stands over its answer. Closing it ends the session.
    public struct AnswersWindow: View {
        public static let id = "answers"
        public static let size = CGSize(width: 680, height: 760)
        public static let leastSize = CGSize(width: 560, height: 520)

        @Environment(\.dismissWindow) private var dismissWindow
        @Environment(\.openWindow) private var openWindow
        private var desk: ComposeDesk { .shared }

        public init() {}

        public var body: some View {
            ZStack {
                Theme.sheet
                if let session = desk.session {
                    SessionHost(session: session) {
                        dismissWindow(id: Self.id)
                    } compose: { target in
                        openWindow(id: ComposeWindow.id, value: target)
                    }
                    .id(session.id)
                }
            }
            .frame(minWidth: Self.leastSize.width, minHeight: Self.leastSize.height)
            .ignoresSafeArea()
            // Nothing to answer: another server, or none.
            .onChange(of: desk.session == nil, initial: true) { _, none in
                if none { dismissWindow(id: Self.id) }
            }
            .focusedSceneValue(
                \.mailCommands,
                MailCommands(write: { openWindow(id: ComposeWindow.id, value: ComposeTarget.new()) }))
        }
    }
#endif
