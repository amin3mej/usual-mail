import SwiftUI
import UsualMailDesign
import UsualMailKit

/// Drafts: every mail that is written and hasn't gone, in every inbox, those the person's agents wrote included, in
/// sections (`DraftSections`). A row opens the composer; its menu deletes it, or takes back one that waits for its
/// time.
struct DraftsView: View {
    let inboxId: String?
    @Environment(MailStore.self) private var store
    @Environment(\.compose) private var compose

    static let empty = "No drafts."
    static let oldServer = "Update your server to write mail from here."

    var body: some View {
        TimelineView(.everyMinute) { _ in rows(now: store.now) }
    }

    private func rows(now: Date) -> some View {
        let drafts = store.lists.drafts(inbox: inboxId)
        let rows = TitledRows(DraftSections.sections(drafts))
        return ScrollView {
            LazyVStack(alignment: .leading, spacing: 24) {
                TitledRowsContent(rows: rows) { draft in
                    DraftRow(draft: draft, inbox: store.lists.inbox(id: draft.inboxId), now: now)
                }
                if drafts.isEmpty && store.hasLoadedFromDisk {
                    quiet(Self.empty).id(ListRowID.words("empty"))
                }
                if compose == nil && store.hasLoadedFromDisk {
                    quiet(Self.oldServer).id(ListRowID.words("server"))
                }
            }
            .scrollTargetLayout()
            .padding(Theme.page)
            .animation(Motion.move, value: rows.ids)
        }
        .scrollIndicators(.never)
        .revealsFirstScreen(hasRows: !drafts.isEmpty)
        .keepsTopRow(rows.ids)
        .listRows { rows.cursorRows { .init(id: $1, opens: .draft($0.id), threads: []) } }
    }

    private func quiet(_ words: String) -> some View {
        Text(verbatim: words)
            .sans(12)
            .foregroundStyle(Theme.sectionTitle)
            .multilineTextAlignment(.center)
            .frame(maxWidth: .infinity)
            .padding(.top, 8)
            .revealOnAppear()
    }
}

/// A draft: whom it goes to by their avatar, its subject, whom and its first words; at the right the company it goes
/// out from and when it was last touched, or when it goes out.
struct DraftRow: View {
    let draft: Draft
    let inbox: Inbox?
    let now: Date
    @Environment(MailStore.self) private var store
    @Environment(\.compose) private var compose
    @Environment(\.stacksLines) private var stacks
    @State private var hovering = false
    @State private var deleting = false

    var body: some View {
        let first = (draft.to + draft.cc + draft.bcc).first
        Button {
            compose?(store.composeTarget(for: draft))
        } label: {
            VStack(alignment: .leading, spacing: 4) {
                HStack(alignment: stacks ? .top : .center, spacing: 6) {
                    Avatar(name: first?.displayName ?? "?", key: first?.email ?? draft.id)
                    titleLine
                }
                Text(verbatim: DraftWords.line(draft))
                    .sans(12)
                    .foregroundStyle(Theme.secondary)
                    .lines(2)
                    .frame(maxWidth: .infinity, alignment: .leading)
                if let failure = DraftWords.failure(draft) {
                    Text(verbatim: failure)
                        .sans(12)
                        .foregroundStyle(UsualColor.danger)
                        .lines(3)
                        .multilineTextAlignment(.leading)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            .contentShape(Rectangle())
            .rowHover()
        }
        .buttonStyle(PlainControlStyle())
        .disabled(compose == nil)
        .onHover { hovering = $0 }
        .rowContextMenu {
            if let compose {
                Button("Open") { compose(store.composeTarget(for: draft)) }
                if draft.state == .queued {
                    Button("Don't send it") { Task { await store.takeBack(draftID: draft.id) } }
                }
            }
            Divider()
            Button("Delete", role: .destructive) { deleting = true }
        }
        .asksToDelete(draft, $deleting, in: store)
        .accessibilityElement(children: .combine)
    }

    /// Beside the avatar: the subject, whether it has files, and at the end the company and when.
    private var titleLine: some View {
        LineOrStack(spacing: 6) {
            Text(verbatim: draft.subject.isEmpty ? "(no subject)" : draft.subject)
                .sans(12)
                .foregroundStyle(Theme.ink)
                .lines(1)
                // All the line but what the rest needs, as in Home.
                .layoutPriority(1)
            HStack(spacing: 6) {
                if draft.files?.isEmpty == false {
                    Icon.attachment.view(size: 12, tint: Theme.secondary)
                }
                LineSpacer(minLength: 12)
                if let inbox {
                    Icon(inbox.icon).view(size: 12, tint: InboxTint.ink(inbox))
                        .help("From \(inbox.name)")
                }
                Text(verbatim: when)
                    .sans(10)
                    .foregroundStyle(Theme.time)
                    .wholeLine()
                    .reveal(hovering || !Pointer.exists || draft.state == .queued)
            }
        }
    }

    private var when: String {
        if draft.state == .queued, let date = draft.sendAt { return SendWords.day(date, now: now) }
        return HomeWords.ago(draft.updatedAt, now: now)
    }
}
