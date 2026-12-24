import SwiftUI
import UsualMailKit

// What a list tells the keys (`ListCursor`) and the person's picks (`ListPicks`), and how its chosen and its picked
// rows look. Nothing where the window gives neither: lists shown on their own. The iPhone has no keys.

extension EnvironmentValues {
    /// The window's cursor; nil where no keys choose rows.
    @Entry var listCursor: ListCursor? = nil
}

extension View {
    /// For a list's scroll view, around a lazy stack with `scrollTargetLayout()`: its rows, in order, for the keys and
    /// for picking, and scrolling to the one the keys choose. `id` is a row's id in the scroll view, where it isn't the
    /// row's own; `mail`, the mail a thread's id is, where the store's lists may not hold it.
    func listRows<ID: Hashable & Sendable>(
        _ rows: @escaping () -> [ListCursor.Row], id: @escaping (ListRowID) -> ID, row: @escaping (ID) -> ListRowID,
        mail: (@MainActor (String) -> MailThread?)? = nil
    ) -> some View {
        modifier(ListRows(rows: rows, id: id, row: row, mail: mail))
    }

    func listRows(
        _ rows: @escaping () -> [ListCursor.Row], mail: (@MainActor (String) -> MailThread?)? = nil
    ) -> some View {
        listRows(rows, id: { $0 }, row: { $0 }, mail: mail)
    }

    /// Marks a row of the list: chosen by the keys it is drawn a little darker, as search's selected result
    /// (`searchRow`), and picked a little too. `reaches`: how far past the view the ground goes above and below it.
    /// `keys`: whether the keys choose among the list's rows; search's page has its own.
    func chosenGround(_ id: ListRowID, reaches: CGFloat = 8, keys: Bool = true) -> some View {
        modifier(ChosenGround(id: id, reaches: reaches, keys: keys))
    }
}

private struct ListRows<ID: Hashable & Sendable>: ViewModifier {
    let rows: () -> [ListCursor.Row]
    let id: (ListRowID) -> ID
    let row: (ID) -> ListRowID
    let mail: (@MainActor (String) -> MailThread?)?
    @Environment(\.listCursor) private var cursor
    @Environment(\.listPicks) private var picks
    @Environment(\.keptScroll) private var kept
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func body(content: Content) -> some View {
        if let cursor, let kept {
            ScrollViewReader { proxy in
                content
                    .onScrollTargetVisibilityChange(idType: ID.self, threshold: 0.5) { cursor.sees($0.map(row)) }
                    .onScrollPhaseChange { _, phase in
                        if FeedView.isPersonsScroll(phase) { cursor.scrolledByHand() }
                    }
                    .onChange(of: rows(), initial: true) { _, rows in
                        cursor.show(rows, in: kept.key)
                        picks?.show(rows, in: kept.key, mail: mail)
                    }
                    .onChange(of: cursor.reveal) { _, reveal in
                        guard let reveal else { return }
                        withAnimation(reduceMotion ? nil : Motion.step) {
                            proxy.scrollTo(id(reveal.id), anchor: reveal.anchor)
                        }
                    }
                    // Back from a mail: the chosen row is in sight, wherever the keys went meanwhile.
                    .task { cursor.showAgain() }
            }
        } else if let picks, let kept {
            content.onChange(of: rows(), initial: true) { _, rows in picks.show(rows, in: kept.key, mail: mail) }
        } else {
            content
        }
    }
}

struct ChosenGround: ViewModifier {
    let id: ListRowID
    let reaches: CGFloat
    var keys = true
    @Environment(\.listCursor) private var cursor
    @Environment(\.listPicks) private var picks

    func body(content: Content) -> some View {
        let chosen = keys && cursor?.chosen == id
        let picked = picks?.holds(id) == true
        content
            .environment(\.pickedRow, picks == nil ? nil : id)
            .background {
                RoundedRectangle(cornerRadius: 10)
                    .fill(Color.black.opacity(Self.darkness(chosen: chosen, picked: picked)))
                    .padding(.horizontal, -8)
                    .padding(.vertical, -reaches)
            }
            .accessibilityAddTraits(chosen || picked ? .isSelected : [])
            .placedForPicking(id)
    }

    /// The row the keys are on stands out among the picked ones too.
    static func darkness(chosen: Bool, picked: Bool) -> Double {
        (chosen ? 0.06 : 0) + (picked ? 0.04 : 0)
    }
}

extension ListCursor.Row {
    /// A row of one mail.
    init(_ threadID: String, id: ListRowID) {
        self.init(id: id, opens: .mail(threadID), threads: [threadID])
    }

    /// A row of a group: it opens its newest, and stands for every thread.
    init(_ shown: String, group: [String], id: ListRowID) {
        self.init(id: id, opens: .mail(shown), threads: group)
    }
}

extension TitledRows {
    /// The rows without the titles, for the keys (`listRows`).
    func cursorRows(_ row: (Row, ListRowID) -> ListCursor.Row) -> [ListCursor.Row] {
        items.compactMap { item in
            if case .row(let shown, _) = item { row(shown, item.id) } else { nil }
        }
    }
}
