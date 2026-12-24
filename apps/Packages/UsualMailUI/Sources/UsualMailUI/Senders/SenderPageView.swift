import SwiftUI
import UsualMailKit

/// Everything one sender sent to an inbox, opened from a mail of theirs (research of 2026-12-23: "it allows you to
/// delete all emails from the sender in question too. I was able to get rid of like 4k emails across two accounts"):
/// who they are, how much it is and what can be done to all of it at once, over the mail itself, newest first. That is
/// what the server holds, done and screened mail too, on Home's rows, the archived ones dimmed. Each page of it is
/// asked for as the end comes near.
struct SenderPageView: View {
    let page: SenderPage
    /// As the mail it was opened from names them.
    let name: String
    let open: (String) -> Void
    @Environment(MailStore.self) private var store

    private static let head = ListRowID.words("sender")
    private static let foot = ListRowID.words("foot")

    var body: some View {
        let threads = page.threads
        let now = store.now
        let dates = MailDate(now: now)
        let inbox = store.lists.inbox(id: page.key.inboxId)
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 24) {
                SenderHead(page: page, name: name)
                    .id(Self.head)
                ForEach(Array(threads.enumerated()), id: \.element.rowID) { index, thread in
                    Self.row(thread, inbox: inbox, now: now, when: dates.words(for: thread.lastMessageAt)) {
                        open(thread.id)
                    }
                    .chosenGround(thread.rowID)
                    .revealOnAppear(delay: Motion.delay(at: index))
                    .onAppear { if thread.id == page.threads.last?.id { more() } }
                    .transition(.blurReveal)
                }
                SenderFoot(page: page, more: more)
                    .id(Self.foot)
            }
            .scrollTargetLayout()
            .picksByDragging()
            .padding(Theme.page)
            .animation(Motion.move, value: threads.map(\.id))
        }
        .scrollIndicators(.never)
        .revealsFirstScreen(hasRows: !threads.isEmpty)
        // Back at the row that was at the top, coming back from a mail (`ScrollPlaces`).
        .keepsTopRow([Self.head] + threads.map(\.rowID) + [Self.foot])
        .listRows {
            threads.map { .init($0.id, id: $0.rowID) }
        } mail: { [weak page] in
            page?.thread(id: $0)
        }
        // Its rows' menus are on it already.
        .environment(\.openSender, nil)
        .task(id: page.key) { if page.mail == nil, page.failure == nil { await page.load() } }
    }

    /// One of their mails.
    static func row(
        _ thread: MailThread, inbox: Inbox?, now: Date, when: String, open: @escaping () -> Void
    ) -> HomeItem {
        HomeItem(
            thread: thread, inbox: inbox, words: SenderRowWords(thread, inbox: inbox, now: now), when: when,
            dims: thread.done, strong: thread.unread, open: open)
    }

    private func more() {
        Task { await page.loadMore() }
    }
}

/// Under their mail: more of it on its way, why it couldn't be had, or that this is all there is here.
private struct SenderFoot: View {
    let page: SenderPage
    let more: () -> Void

    var body: some View {
        Group {
            if let failure = page.failure {
                VStack(spacing: 10) {
                    Text(verbatim: failure)
                        .font(Theme.sans(12))
                        .foregroundStyle(Theme.sectionTitle)
                        .multilineTextAlignment(.center)
                    Button {
                        Task { await page.load() }
                    } label: {
                        PaperButtonLabel(title: "Try again")
                    }
                    .buttonStyle(PlainControlStyle())
                }
            } else if page.mail == nil {
                ProgressView().controlSize(.small)
            } else if page.hasMore, page.acting == nil {
                // With every row gone (thrown away one by one) none is left to ask for the next.
                ProgressView().controlSize(.small)
                    .task(id: page.threads.isEmpty) { if page.threads.isEmpty { more() } }
            } else if !page.threads.isEmpty {
                Text(verbatim: SenderWords.foot)
                    .font(Theme.sans(10))
                    .foregroundStyle(Theme.time)
                    .multilineTextAlignment(.center)
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.top, 8)
    }
}
