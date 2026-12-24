import SwiftUI

// What a list tells the keys (`ListCursor`), and how its chosen row looks. Nothing where the window gives no cursor: the
// iPhone, and lists shown on their own.

extension EnvironmentValues {
    /// The window's cursor; nil where no keys choose rows.
    @Entry var listCursor: ListCursor? = nil
}

extension View {
    /// For a list's scroll view, around a lazy stack with `scrollTargetLayout()`: its rows, in order, for the keys, and
    /// scrolling to the one they choose. `id` is a row's id in the scroll view, where it isn't the row's own.
    func listRows<ID: Hashable & Sendable>(
        _ rows: @escaping () -> [ListCursor.Row], id: @escaping (ListRowID) -> ID, row: @escaping (ID) -> ListRowID
    ) -> some View {
        modifier(ListRows(rows: rows, id: id, row: row))
    }

    func listRows(_ rows: @escaping () -> [ListCursor.Row]) -> some View {
        listRows(rows, id: { $0 }, row: { $0 })
    }

    /// Draws the row chosen by the keys a little darker, as search's selected result (`searchRow`). `reaches`: how far
    /// past the view the ground goes above and below it.
    func chosenGround(_ id: ListRowID, reaches: CGFloat = 8) -> some View {
        modifier(ChosenGround(id: id, reaches: reaches))
    }
}

private struct ListRows<ID: Hashable & Sendable>: ViewModifier {
    let rows: () -> [ListCursor.Row]
    let id: (ListRowID) -> ID
    let row: (ID) -> ListRowID
    @Environment(\.listCursor) private var cursor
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
                    .onChange(of: rows(), initial: true) { _, rows in cursor.show(rows, in: kept.key) }
                    .onChange(of: cursor.reveal) { _, reveal in
                        guard let reveal else { return }
                        withAnimation(reduceMotion ? nil : Motion.step) {
                            proxy.scrollTo(id(reveal.id), anchor: reveal.anchor)
                        }
                    }
                    // Back from a mail: the chosen row is in sight, wherever the keys went meanwhile.
                    .task { cursor.showAgain() }
            }
        } else {
            content
        }
    }
}

private struct ChosenGround: ViewModifier {
    let id: ListRowID
    let reaches: CGFloat
    @Environment(\.listCursor) private var cursor

    func body(content: Content) -> some View {
        let chosen = cursor?.chosen == id
        content
            .background {
                RoundedRectangle(cornerRadius: 10)
                    .fill(Color.black.opacity(chosen ? 0.06 : 0))
                    .padding(.horizontal, -8)
                    .padding(.vertical, -reaches)
            }
            .accessibilityAddTraits(chosen ? .isSelected : [])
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
