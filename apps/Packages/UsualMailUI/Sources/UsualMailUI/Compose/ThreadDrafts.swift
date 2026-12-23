import SwiftUI
import UsualMailDesign
import UsualMailKit

/// The answers to an open mail that haven't gone yet, under its messages: the person's unfinished one, an agent's, one
/// waiting for its time, one that failed; and for a day one that went out with something to know about it.
struct ThreadDrafts: View {
    let drafts: [Draft]

    var body: some View {
        ForEach(drafts) { draft in
            DraftBox(draft: draft)
                .transition(.blurReveal)
        }
    }

    /// The ones worth showing: a sent one only for its note.
    static func shown(_ drafts: [Draft]) -> [Draft] {
        drafts.filter { $0.state != .sent || !($0.note ?? "").isEmpty }
    }
}

private struct DraftBox: View {
    let draft: Draft
    @Environment(MailStore.self) private var store
    @Environment(\.compose) private var compose

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                (draft.state == .failed ? Icon.alert : draft.state == .queued ? .sendLater : .drafts)
                    .view(size: 14, tint: draft.state == .failed ? UsualColor.danger : Theme.secondary)
                Text(verbatim: DraftWords.title(draft, now: store.now))
                    .font(Theme.sans(12, weight: .medium))
                    .foregroundStyle(Theme.ink)
                    .lineLimit(2)
                Spacer(minLength: 8)
                if let compose, let action = DraftWords.action(draft) {
                    Button {
                        compose(store.composeTarget(for: draft))
                    } label: {
                        PaperButtonLabel(title: action)
                    }
                    .buttonStyle(PlainControlStyle())
                }
            }
            if let failure = DraftWords.failure(draft) ?? draft.note {
                Text(verbatim: failure)
                    .font(Theme.sans(12))
                    .foregroundStyle(draft.state == .failed ? UsualColor.danger : Theme.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            let preview = DraftWords.preview(draft)
            if !preview.isEmpty {
                Text(verbatim: preview)
                    .font(Theme.sans(12))
                    .foregroundStyle(Theme.secondary)
                    .lineLimit(3)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(12)
        .background(.white, in: RoundedRectangle(cornerRadius: 16))
        .overlay(RoundedRectangle(cornerRadius: 16).stroke(Theme.hairline, lineWidth: 1))
        .contextMenu {
            if draft.state != .sending && draft.state != .sent {
                Button("Delete", role: .destructive) { Task { await store.deleteDraft(draft) } }
            }
        }
        .accessibilityElement(children: .contain)
    }
}
