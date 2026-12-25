import SwiftUI
import UsualMailKit

/// To reply on a server that works out who owes an answer (`MailStore.hasAnswers`; the owner's order of 2026-12-23): the
/// mail the person put here to answer later, then the two lists that fill themselves (docs/contract-answers.md), "You owe
/// a reply" and "They owe you a reply", the longest waiting first. Every inbox's, as the rail's lists are. Each is Home's
/// row, with its own words for a receipt or a notification put here (`RailList.words`); one on the two lists says how long
/// it has waited, with "Reply" or "Nudge" and its check beside it (`OwedActions`). A click opens the mail.
struct ToReplyView: View {
    let inboxId: String?
    let open: (String) -> Void
    @Environment(MailStore.self) private var store
    @Environment(\.answerAll) private var answerAll

    /// Shown when nothing waits on either side.
    static let emptyWords = "Nothing to reply to."

    var body: some View {
        // Read again each minute, so the days move on at midnight while the window is open.
        TimelineView(.everyMinute) { _ in rows(now: store.now, timeZone: .current) }
    }

    private func rows(now: Date, timeZone: TimeZone) -> some View {
        let list = ToReplyList(store.lists, inbox: inboxId)
        let rows = TitledRows(list.sections.map { (title: $0.title, rows: $0.rows) })
        // With one, its own button does.
        let mine = answerAll == nil ? [] : list.mine(in: store)
        return ScrollView {
            // Lazy, as every list; one stack of titles and rows, so its kept place is a row (`keepsTopRow`).
            LazyVStack(alignment: .leading, spacing: 24) {
                if let answerAll, mine.count > 1 {
                    Button {
                        answerAll(mine)
                    } label: {
                        PaperButtonLabel(title: SessionWords.title, icon: .toReply)
                    }
                    .buttonStyle(PlainControlStyle())
                    .tooltip(SessionWords.explained(drafts: store.draftsAnswers), edge: .bottom)
                    .accessibilityHint(SessionWords.explained(drafts: store.draftsAnswers))
                    .frame(maxWidth: .infinity)
                    .revealOnAppear()
                    .id(ListRowID.words("answer"))
                }
                TitledRowsContent(rows: rows) { row in rowView(row, now: now, timeZone: timeZone) }
                if rows.items.isEmpty && store.hasLoadedFromDisk {
                    Text(verbatim: Self.emptyWords)
                        .sans(12)
                        .foregroundStyle(Theme.sectionTitle)
                        .frame(maxWidth: .infinity)
                        .padding(.top, 8)
                        .revealOnAppear()
                        .id(ListRowID.words("empty"))
                }
                if let note = AIWords.note(status: store.aiStatus, threads: list.summarized) {
                    Text(verbatim: note)
                        .sans(10)
                        .foregroundStyle(Theme.time)
                        .multilineTextAlignment(.center)
                        .frame(maxWidth: .infinity)
                        .padding(.top, 8)
                        .revealOnAppear(delay: Motion.longestWait)
                        .id(ListRowID.words("note"))
                }
            }
            .scrollTargetLayout()
            .picksByDragging()
            .padding(Theme.page)
            .animation(Motion.move, value: rows.ids)
        }
        .scrollIndicators(.never)
        .revealsFirstScreen(hasRows: !rows.items.isEmpty)
        // Back at the row that was at the top, coming back to this stack or from a mail (`ScrollPlaces`).
        .keepsTopRow(rows.ids)
        .listRows { rows.cursorRows { .init($0.id, id: $1) } }
    }

    private func rowView(_ row: ToReplyList.Row, now: Date, timeZone: TimeZone) -> some View {
        let thread = row.thread
        let inbox = store.lists.inbox(id: thread.inboxId)
        let owed = row.side != nil
        // The buttons beside the mail, or under it where the mail needs the whole width (`stacksLines`).
        return LineOrStack(spacing: 12) {
            HomeItem(
                thread: thread, inbox: inbox,
                words: owed
                    ? nil
                    : RailList.words(
                        for: thread, inbox: inbox, today: CalendarDay(now, in: timeZone),
                        twelveHour: EventWords.usesTwelveHours(.current), timeZone: timeZone),
                when: owed ? OwedWords.waited(since: thread.lastMessageAt, now: now, timeZone: timeZone) : nil
            ) { open(thread.id) }
            if let side = row.side { OwedActions(threadID: thread.id, side: side) }
        }
    }
}

/// To reply's rows in their sections, from the copy. A thread is in one of them alone: the contract leaves what the
/// person put here out of the two lists, and one side at most owes an answer.
struct ToReplyList: Equatable {
    struct Row: Equatable, Identifiable {
        let thread: MailThread
        /// Who owes the answer. Nil for a mail the person put here.
        let side: AnswerOwedBy?
        var id: String { thread.id }
    }

    struct Section: Equatable {
        let title: String
        let rows: [Row]
    }

    let sections: [Section]

    init(_ lists: MailLists, inbox inboxId: String?) {
        let later = lists.threads(on: .replyLater, inbox: inboxId).map { Row(thread: $0, side: nil) }
        let owed = AnswerOwedBy.known.compactMap { side in
            side.listName.map { name in
                Section(
                    title: name, rows: lists.answers(owedBy: side, inbox: inboxId).map { Row(thread: $0, side: side) })
            }
        }
        // The title is the button's that puts a mail here.
        sections = ([Section(title: BarAction.replyLater.title, rows: later)] + owed).filter { !$0.rows.isEmpty }
    }

    /// The mails that wait for the person's answer, to go through one by one (`ReplySession`): what they put here, then what
    /// they owe. Not one that can't be answered now: its inbox is paused, or its sender still waits in Screening.
    @MainActor
    func mine(in store: MailStore) -> [ReplySession.Item] {
        sections.flatMap(\.rows).filter { row in
            row.side != .them && !row.thread.screened && store.lists.inbox(id: row.thread.inboxId)?.isPaused == false
        }
        .map { ReplySession.Item(threadId: $0.id, owed: $0.side == .you) }
    }

    /// The threads the server's AI summarizes: a done one, as most the others owe an answer on are, is never sent to it,
    /// so it waits for no summary.
    var summarized: [MailThread] { sections.flatMap(\.rows).map(\.thread).filter { !$0.done } }
}
