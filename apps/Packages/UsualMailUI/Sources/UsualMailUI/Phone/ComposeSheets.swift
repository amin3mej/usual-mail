#if os(iOS)
    import SwiftUI
    import UsualMailKit

    /// The mail being written, in a sheet (`ComposeHost`).
    struct ComposeSheet: ViewModifier {
        @Binding var target: ComposeTarget?
        @Environment(MailStore.self) private var store

        func body(content: Content) -> some View {
            content.sheet(item: $target) { shown in
                ComposeHost(target: shown) {
                    if target == shown { target = nil }
                } reopen: {
                    target = $0
                }
                .environment(\.senderPictures, store.senderPictures)
                // Its x closes it, and a swipe down still does: no handle over its title.
                .presentationDragIndicator(.hidden)
                .presentationBackground(Theme.sheet)
                .preferredColorScheme(.light)
            }
        }
    }

    /// The mails being answered one by one, in a sheet (`SessionHost`), and over it a mail opened from there that isn't one
    /// of them.
    struct AnswersSheet: ViewModifier {
        @Binding var session: ReplySession?
        /// Opens a composer once the sheet is gone, for an answer that couldn't be saved.
        let reopen: @MainActor (ComposeTarget) -> Void

        func body(content: Content) -> some View {
            content.sheet(item: $session) { shown in
                Host(session: shown, reopen: reopen) {
                    if session === shown { session = nil }
                }
                .presentationDragIndicator(.hidden)
                .presentationBackground(Theme.sheet)
                .preferredColorScheme(.light)
            }
        }

        private struct Host: View {
            let session: ReplySession
            let reopen: @MainActor (ComposeTarget) -> Void
            let close: () -> Void
            @State private var composing: ComposeTarget?
            @State private var gone = false

            var body: some View {
                SessionHost(session: session, close: close) { target in
                    if gone { reopen(target) } else { composing = target }
                }
                .modifier(ComposeSheet(target: $composing))
                .environment(session.store)
                .onDisappear { gone = true }
            }
        }
    }
#endif
