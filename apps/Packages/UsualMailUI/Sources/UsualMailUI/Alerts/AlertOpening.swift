import SwiftUI
import UsualMailKit

/// What pressing an alert opens.
struct AlertOpening: Equatable {
    let subject: AlertSubject
    /// Its "Reply" was pressed.
    var replies = false

    /// Goes to its mail, over whatever shows. A new sender's opens from Screening, where they are let in or blocked.
    /// Returns what the composer opens for: the answer, or the mail that didn't go out.
    func open(in nav: inout Navigation) -> ComposeTarget? {
        if subject.kind == .sendFailed { return subject.draftID.map { .draft($0) } }
        guard let thread = subject.threadID else { return nil }
        if subject.kind == .newSender {
            nav.choose(profile: nil)
            nav.show(.screening)
        }
        nav.openCode(thread)
        return replies ? .reply(threadId: thread) : nil
    }
}

/// What a mail window does about alerts, once it shows mail: settles whether this device shows them, on a server that
/// raises them, and opens what the person pressed. An iPhone app stays open for weeks, so there each time it comes to
/// the front counts as an opening.
struct AlertsInWindow: ViewModifier {
    @Binding var nav: Navigation
    @Environment(MailStore.self) private var store
    @Environment(\.compose) private var compose
    #if os(iOS)
        @Environment(\.scenePhase) private var phase
        private var isOpen: Bool { phase == .active }
    #else
        private let isOpen = true
    #endif
    private var desk: AlertDesk { .shared }

    func body(content: Content) -> some View {
        content
            .task(id: store.raisesAlerts && isOpen) {
                if store.raisesAlerts, isOpen { await desk.settle(with: store) }
            }
            .onChange(of: desk.opening, initial: true) { _, opening in
                guard let opening, !store.isSample else { return }
                desk.opening = nil
                let target = withAnimation(Motion.move) { opening.open(in: &nav) }
                if let target { compose?(target) }
            }
    }
}
