import SwiftUI
import UsualMailKit

/// A section's title, centred over its rows. In a list whose sections hold mail that has been seen to once it has been
/// seen (Home, Updates, Receipts), "Archive all" stands at its right end, for the whole section in one go; a right
/// click on the title, or a press on it on the iPhone, has that, marking all of it read and selecting it.
struct SectionTitle: View {
    let title: String
    /// The section's rows and the mails they stand for; none in a list whose sections aren't archived.
    var section: SectionMails = .init()

    var body: some View {
        Text(verbatim: title)
            .font(Theme.sans(12, weight: .semibold))
            .foregroundStyle(Theme.sectionTitle)
            .frame(maxWidth: .infinity)
            .accessibilityAddTraits(.isHeader)
            .contentShape(Rectangle())
            .modifier(SectionMenu(section: section))
            .overlay(alignment: .trailing) { ArchiveAll(section: section, title: title) }
    }
}

/// The rows under one title, and the mails they stand for.
struct SectionMails: Equatable {
    var rows: [ListRowID] = []
    var mails: [String] = []

    /// One mail has its own row's ways.
    var isOffered: Bool { mails.count > 1 }
}

/// "Archive all", in the quietest words of the list; away while mails are picked, when the bar's buttons are theirs.
struct ArchiveAll: View {
    let section: SectionMails
    /// The section, for VoiceOver.
    let title: String
    @Environment(MailStore.self) private var store
    @Environment(\.listPicks) private var picks

    static let words = "Archive all"
    /// How far around the words a press counts, for a finger.
    private static let reach =
        Pointer.exists
        ? EdgeInsets(top: 6, leading: 8, bottom: 6, trailing: 8)
        : EdgeInsets(top: 16, leading: 20, bottom: 16, trailing: Theme.pageInset)

    var body: some View {
        if section.isOffered {
            let picking = picks?.isPicking == true
            Button {
                Task { await store.perform(.done, together: section.mails) }
            } label: {
                ArchiveAllLabel()
                    .padding(Self.reach)
                    .contentShape(Rectangle())
            }
            .buttonStyle(PlainControlStyle())
            .padding(.vertical, -Self.reach.top)
            .padding(.trailing, -Self.reach.trailing)
            .disabled(picking)
            .opacity(picking ? 0 : 1)
            .animation(Motion.reveal, value: picking)
            .accessibilityLabel("Archive all \(section.mails.count) mails in \(title)")
            .accessibilityHidden(picking)
        }
    }
}

private struct ArchiveAllLabel: View {
    @Environment(\.isControlHovered) private var hovered

    var body: some View {
        Text(verbatim: ArchiveAll.words)
            .font(Theme.sans(10))
            .foregroundStyle(hovered ? Theme.ink : Theme.time)
            .animation(Motion.step, value: hovered)
    }
}

/// The title's menu, with how many mails each choice is about: a row may stand for a group.
private struct SectionMenu: ViewModifier {
    let section: SectionMails
    @Environment(MailStore.self) private var store: MailStore?
    @Environment(\.listPicks) private var picks

    func body(content: Content) -> some View {
        if section.isOffered, let store {
            content.contextMenu {
                let count = section.mails.count
                if let picks {
                    Button("Select all \(count)") { picks.pick(section.rows) }
                    Divider()
                }
                let unread = section.mails.filter { store.lists.thread(id: $0)?.unread == true }
                if !unread.isEmpty {
                    Button("Mark all as read") { Task { await store.perform(.read, together: unread) } }
                }
                Button("Archive all \(count)") { Task { await store.perform(.done, together: section.mails) } }
            }
        } else {
            content
        }
    }
}
