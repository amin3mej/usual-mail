import SwiftUI
import UsualMailKit

/// A section's title, centred over its rows. In a list whose sections hold mail that has been seen to once it has been
/// seen (Home, Updates, Receipts), the Mac has "Archive all" at its right end, for the whole section in one go, and under
/// it where large text leaves no room for both on a line; a right click on the title, or a long press on it on the
/// iPhone, has that, marking all of it read and selecting it.
struct SectionTitle: View {
    let title: String
    /// The section's rows and the mails they stand for; none in a list whose sections aren't archived.
    var section: SectionMails = .init()
    @Environment(\.stacksLines) private var stacks

    var body: some View {
        if stacks, section.isOffered, ArchiveAll.shows {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 12) {
                    // As wide as what stands at the other end, so the title keeps the middle.
                    ArchiveAll(section: section, title: title).fixedSize().hidden()
                    words.fixedSize().frame(maxWidth: .infinity).modifier(SectionMenu(section: section))
                    ArchiveAll(section: section, title: title).fixedSize()
                }
                VStack(spacing: 4) {
                    words.modifier(SectionMenu(section: section))
                    ArchiveAll(section: section, title: title)
                        // In the middle by its words, not by how far around them a press counts.
                        .padding(.leading, -ArchiveAll.reach.leading)
                }
                .frame(maxWidth: .infinity)
            }
        } else {
            words
                .frame(maxWidth: .infinity)
                .contentShape(Rectangle())
                .modifier(SectionMenu(section: section))
                .overlay(alignment: .trailing) { ArchiveAll(section: section, title: title) }
        }
    }

    private var words: some View {
        Text(verbatim: title)
            .sans(12, weight: .semibold)
            .foregroundStyle(Theme.sectionTitle)
            .multilineTextAlignment(.center)
            .accessibilityAddTraits(.isHeader)
    }
}

/// The rows under one title, and the mails they stand for.
struct SectionMails: Equatable {
    var rows: [ListRowID] = []
    var mails: [String] = []

    /// One mail has its own row's ways.
    var isOffered: Bool { mails.count > 1 }
}

/// "Archive all", in the quietest words of the list; away while mails are picked, when the bar's buttons are theirs. Not
/// on the iPhone (the owner's words of 2026-12-28: "remove the archive all button in mobile, which I see everywhere in
/// the list"), where the title's menu has it.
struct ArchiveAll: View {
    let section: SectionMails
    /// The section, for VoiceOver.
    let title: String
    @Environment(MailStore.self) private var store
    @Environment(\.listPicks) private var picks

    static let words = "Archive all"
    static let shows = Pointer.exists
    /// How far around the words a press counts.
    fileprivate static let reach = EdgeInsets(top: 6, leading: 8, bottom: 6, trailing: 8)

    var body: some View {
        if section.isOffered, Self.shows {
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
            .sans(10)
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
