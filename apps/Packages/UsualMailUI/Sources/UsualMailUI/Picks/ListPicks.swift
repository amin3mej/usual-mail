import SwiftUI
import UsualMailKit

/// The rows the person has picked in the list on show, to do one thing to all of them (research of 2026-12-23: "find
/// myself doing it one page of 50 emails at a time, having to check off boxes to select"). On the Mac a click on a
/// row's sender picture picks it, as ⌘ and a click anywhere on it does, ⇧ and a click every row up to it, and so do X,
/// ⇧ with the arrows and ⌘A. On the iPhone a tap on a picture picks it, and pressing one and dragging picks every row
/// the finger passes. While any is picked, the window's bar is theirs (`PicksBar`).
///
/// Mails are picked, not places: a row that moves in the list (read on the phone, so from New to Seen) stays picked,
/// one that goes is let go, and mail that joins a picked group later isn't acted on. Another list, a mail opened, and
/// doing something to them end it.
@MainActor
@Observable
final class ListPicks {
    /// One go at picking: the row it began on, the one it is at, and all between them.
    private struct Stroke {
        let start: ListRowID
        var end: ListRowID
        /// Picks them; lets them go when it began on a picked row.
        let picks: Bool
        /// What was picked before it.
        let before: Set<String>
    }

    /// The rows picked.
    private(set) var picked: Set<ListRowID> = []
    /// Whether any is: then a tap picks rather than opens. On its own, so what only asks this isn't drawn again with
    /// every row.
    private(set) var isPicking = false
    /// Whether they are every row there is.
    private(set) var isAll = false
    /// The mails picked: every thread of each picked row.
    @ObservationIgnored private(set) var threads: Set<String> = []
    /// The list `rows` are from.
    @ObservationIgnored private(set) var list: ScrollPlaces.Key?
    /// The rows that can be picked, in order: those that stand for mail, so not a draft.
    @ObservationIgnored private(set) var rows: [ListCursor.Row] = []
    /// On the iPhone, the rows near the screen and where they are in their list (`PlacedRow`).
    @ObservationIgnored var places: [ListRowID: RowPlace] = [:]
    /// The mail a row's thread is, where the store's lists may not hold it: search's results, a sender's page.
    @ObservationIgnored private var mail: (@MainActor (String) -> MailThread?)?
    /// Told once something was done to the picked mails, where the list doesn't follow by itself (search's results).
    @ObservationIgnored private var acted: (@MainActor () -> Void)?
    @ObservationIgnored private var stroke: Stroke?

    func holds(_ row: ListRowID) -> Bool { picked.contains(row) }

    var frames: [ListRowID: CGRect] { places.compactMapValues(\.frame) }

    /// The mails picked, in the list's order.
    var ids: [String] { rows.flatMap(\.threads).filter(threads.contains) }

    /// The mails picked, in the list's order, as they are now.
    func mails(in store: MailStore) -> [MailThread] {
        guard isPicking else { return [] }
        if let mail { return ids.compactMap(mail) }
        let held = Dictionary(store.lists.everyThread.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        return ids.compactMap { held[$0] }
    }

    /// The mail one of the list's threads is now.
    func mail(_ id: String, in store: MailStore) -> MailThread? {
        mail?(id) ?? store.lists.thread(id: id)
    }

    /// The rows `list` shows now, in order.
    func show(
        _ rows: [ListCursor.Row], in list: ScrollPlaces.Key, mail: (@MainActor (String) -> MailThread?)? = nil,
        acted: (@MainActor () -> Void)? = nil
    ) {
        if list != self.list { clear() }
        self.list = list
        self.rows = rows.filter { !$0.threads.isEmpty }
        self.mail = mail
        self.acted = acted
        if isPicking { take(threads) }
    }

    /// Does `action` to the picked mails (`PickedMails.targets`), and lets them go.
    func act(_ action: ActionInput, in store: MailStore, index: TaskRowIndex) {
        let targets = PickedMails(mails(in: store)).targets(of: action, index: index)
        let acted = acted
        clear()
        guard !targets.isEmpty else { return }
        Task {
            await store.perform(action, together: targets)
            acted?()
        }
    }

    // MARK: Picking

    /// Picks the row, or lets it go. The next stretch starts from it.
    func toggle(_ row: ListRowID) {
        guard index(of: row) != nil else { return }
        stroke = Stroke(start: row, end: row, picks: !picked.contains(row), before: threads)
        draw()
    }

    /// Does the same to every row from the one toggled last to this one; to fewer than before, when it is nearer. With
    /// none toggled, picks from `start`, or the row alone.
    func stretch(to row: ListRowID, from start: ListRowID? = nil) {
        guard index(of: row) != nil else { return }
        if stroke.flatMap({ index(of: $0.start) }) == nil {
            stroke = Stroke(start: start ?? row, end: row, picks: true, before: threads)
        }
        stroke?.end = row
        draw()
    }

    /// The same with ⇧ and an arrow, from the row the keys were on: on from there if it is the one reached last, else a
    /// stretch of its own.
    func stretch(to row: ListRowID, walkingFrom start: ListRowID) {
        if end != start { stroke = nil }
        stretch(to: row, from: start)
    }

    /// The row the last stretch reached; nil once nothing is being stretched.
    var end: ListRowID? { isPicking ? stroke?.end : nil }

    /// Picks these too: a section's.
    func pick(_ rows: [ListRowID]) {
        stroke = nil
        take(threads.union(self.rows.filter { rows.contains($0.id) }.flatMap(\.threads)))
    }

    func pickAll() {
        stroke = nil
        take(Set(rows.flatMap(\.threads)))
    }

    /// Lets everything go. False when nothing was picked.
    @discardableResult
    func clear() -> Bool {
        defer {
            stroke = nil
            take([])
        }
        return isPicking
    }

    private func draw() {
        guard let stroke, let start = index(of: stroke.start), let end = index(of: stroke.end) else { return }
        let between = rows[min(start, end)...max(start, end)].flatMap(\.threads)
        take(stroke.picks ? stroke.before.union(between) : stroke.before.subtracting(between))
    }

    /// Picks these mails, of those the list has.
    private func take(_ wanted: Set<String>) {
        var threads: Set<String> = []
        var picked: Set<ListRowID> = []
        if !wanted.isEmpty {
            for row in rows {
                let held = row.threads.filter(wanted.contains)
                guard !held.isEmpty else { continue }
                threads.formUnion(held)
                picked.insert(row.id)
            }
        }
        self.threads = threads
        if self.picked != picked { self.picked = picked }
        if isPicking == picked.isEmpty { isPicking.toggle() }
        let isAll = !picked.isEmpty && picked.count == rows.count
        if self.isAll != isAll { self.isAll = isAll }
    }

    private func index(of row: ListRowID) -> Int? {
        rows.firstIndex { $0.id == row }
    }
}

extension EnvironmentValues {
    /// The window's picks; nil where rows can't be picked.
    @Entry var listPicks: ListPicks? = nil
    /// The row this view is in, for picking it; nil outside a list whose rows can be picked.
    @Entry var pickedRow: ListRowID? = nil
}
