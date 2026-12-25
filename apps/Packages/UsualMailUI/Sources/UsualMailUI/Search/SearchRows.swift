import SwiftUI
import UsualMailDesign
import UsualMailKit

/// A thread found, on one line as the classic inbox draws it (`AllMailRow`): the avatar, the sender with the message
/// count, the quiet word for where it lives (`SearchWords.place`), the subject with the matched words strong (or as it
/// is) and the excerpt (or the opening words), an attachment mark, the date. Unread the classic way. A click opens the
/// mail page; a right click shows the row's menu (archived mail offers "Move to Inbox"); it drags onto the rail like the
/// classic inbox's rows.
struct SearchHitRow: View {
    let hit: SearchHit
    let inbox: Inbox?
    let dates: MailDate
    let now: Date
    let selected: Bool
    let open: () -> Void
    /// After a choice from the row's menu is done (the menu does it, `rowMenu`): search asks its results again.
    let acted: () -> Void
    private let press = PressesRow()
    @Environment(\.dynamicTypeSize) private var textSize

    var body: some View {
        let thread = hit.thread
        let row = AllMailRow(thread, inbox: inbox, dates: dates)
        let weight: UsualFontWeight = row.strong ? .semibold : .regular
        let place = SearchWords.place(of: thread, now: now)
        Button {
            press(open)
        } label: {
            MailLine {
                Avatar(name: row.avatarName, key: row.avatarKey, avatar: row.avatar)
            } sender: {
                MailLineSender(name: row.sender, count: row.count, strong: row.strong)
            } label: {
                Text(verbatim: place)
                    .sans(10)
                    .foregroundStyle(Theme.time)
                    .fixedSize()
                    .padding(.trailing, 8)
            } subject: {
                Text(Self.line(hit, weight: weight, at: textSize))
                    .lines(1)
                    .truncationMode(.tail)
                    .frame(maxWidth: .infinity, alignment: .leading)
            } trailing: {
                MailLineEnd(hasAttachments: row.hasAttachments, date: row.date, strong: row.strong)
            }
            .searchRow(selected: selected)
        }
        .buttonStyle(PlainControlStyle())
        #if os(macOS)
            .pickMark(top: SearchRowLayout.margin)
        #endif
        .rowMenu(for: thread, now: now, open: open, acted: acted)
        .mailDraggable([thread.id], name: row.sender, subject: row.subject)
        .accessibilityElement(children: .combine)
        .accessibilityLabel(
            [row.strong ? "Unread" : nil, row.sender, place, row.subject, row.date].compactMap { $0 }.joined(
                separator: ". ")
        )
        .accessibilityAddTraits(selected ? .isSelected : [])
        .pickAction()
        #if os(iOS)
            .pickMark(top: SearchRowLayout.margin)
        #endif
    }

    /// The subject (matched words strong) in ink, then " — " and the excerpt (matched words strong) in the secondary
    /// tone, as one line cut at its end.
    static func line(_ hit: SearchHit, weight: UsualFontWeight, at textSize: DynamicTypeSize) -> AttributedString {
        let subject = SearchWords.highlighted(
            SearchWords.subject(of: hit), weight: weight, color: Theme.ink, at: textSize)
        let excerpt = SearchWords.excerpt(of: hit)
        guard !excerpt.isEmpty else { return subject }
        var dash = AttributedString(" — ")
        dash.font = Theme.sans(12, at: textSize)
        dash.foregroundColor = Theme.secondary
        return subject + dash + SearchWords.highlighted(excerpt, color: Theme.secondary, at: textSize)
    }
}

/// A sender found by the text: their initials, name, address and how many mails; a click shows everything from them.
struct SearchPersonRow: View {
    let person: SearchPerson
    let selected: Bool
    let choose: () -> Void

    var body: some View {
        let words = SearchWords.person(person)
        Button(action: choose) {
            HStack(spacing: 8) {
                Avatar(name: person.name ?? person.email, key: person.email.lowercased(), avatar: nil)
                LineOrStack(spacing: 8) {
                    Text(verbatim: words.name)
                        .sans(12)
                        .foregroundStyle(Theme.ink)
                        .lines(1)
                    Text(verbatim: words.detail)
                        .sans(10)
                        .foregroundStyle(Theme.time)
                        .lines(1)
                }
                Spacer(minLength: 0)
            }
            .grownFrame(minHeight: Avatar.side)
            .searchRow(selected: selected)
        }
        .buttonStyle(PlainControlStyle())
        .accessibilityElement(children: .combine)
        .accessibilityLabel("Everything from \(words.name)")
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

/// An older mail in the mailbox, on the same line as a thread found: who, how many messages, where it is ("In Gmail"),
/// the subject and the mailbox's own preview, an attachment mark, the date. A click brings it in and opens it; while it comes, a
/// spinner; if it can't, why, under it.
struct RemoteHitRow: View {
    let hit: RemoteHit
    let provider: ProviderKind?
    let dates: MailDate
    let selected: Bool
    let opening: Bool
    let problem: String?
    let open: () -> Void
    @Environment(\.dynamicTypeSize) private var textSize

    var body: some View {
        let name = HomeWords.oneLine(hit.from.displayName)
        let subject = HomeWords.oneLine(hit.subject)
        VStack(alignment: .leading, spacing: 4) {
            Button(action: open) {
                MailLine {
                    Avatar(name: hit.from.displayName, key: hit.from.email.lowercased(), avatar: nil)
                } sender: {
                    MailLineSender(
                        name: name.isEmpty ? hit.from.email : name,
                        count: hit.messageCount > 1 ? "\(hit.messageCount)" : nil, strong: false)
                } label: {
                    Text(verbatim: SearchWords.remotePlace(hit, in: provider))
                        .sans(10)
                        .foregroundStyle(Theme.time)
                        .fixedSize()
                        .padding(.trailing, 8)
                } subject: {
                    Text(Self.line(subject: subject, snippet: HomeWords.oneLine(hit.snippet), at: textSize))
                        .lines(1)
                        .truncationMode(.tail)
                        .frame(maxWidth: .infinity, alignment: .leading)
                } trailing: {
                    if opening {
                        ProgressView().controlSize(.mini).padding(.leading, 12)
                    }
                    MailLineEnd(
                        hasAttachments: hit.hasAttachments, date: dates.words(for: hit.lastMessageAt), strong: false)
                }
                .searchRow(selected: selected)
            }
            .buttonStyle(PlainControlStyle())
            .disabled(opening)
            .accessibilityElement(children: .combine)
            .accessibilityLabel("\(name), \(SearchWords.remotePlace(hit, in: provider)). \(subject)")
            .accessibilityAddTraits(selected ? .isSelected : [])
            if let problem {
                Text(verbatim: problem)
                    .sans(10)
                    .foregroundStyle(UsualColor.danger)
                    .pastPicture(8)
                    .padding(.bottom, 8)
                    .transition(.blurReveal)
            }
        }
    }

    private static func line(subject: String, snippet: String, at textSize: DynamicTypeSize) -> AttributedString {
        var line = AttributedString(subject.isEmpty ? "(no subject)" : subject)
        line.font = Theme.sans(12, at: textSize)
        line.foregroundColor = Theme.ink
        guard !snippet.isEmpty else { return line }
        var opening = AttributedString(" — \(snippet)")
        opening.font = Theme.sans(12, at: textSize)
        opening.foregroundColor = Theme.secondary
        return line + opening
    }
}

enum SearchRowLayout {
    /// How far a row's words and picture are from its top and its foot, as the classic inbox's.
    static let margin: CGFloat = 8
}

extension View {
    /// A search row's highlight: the pointer's soft one (`rowHover`), or a firmer one while the arrows select it, with
    /// the classic inbox's spacing.
    func searchRow(selected: Bool) -> some View {
        rowHover()
            .background {
                RoundedRectangle(cornerRadius: 10)
                    .fill(Color.black.opacity(selected ? 0.06 : 0))
                    .padding(-8)
            }
            .padding(.vertical, SearchRowLayout.margin)
            .contentShape(Rectangle())
    }
}
