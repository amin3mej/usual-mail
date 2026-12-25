import SwiftUI

/// Which row of the list on show the person's keys are on, on the Mac (`KeysInWindow`): J and K or the arrows move it,
/// and a letter acts on it. Every list says which rows it shows (`listRows`); the rows it showed last stay while a mail
/// opened from it is read, so the keys go from mail to mail without going back.
///
/// Nothing is drawn chosen until a key is used, so whoever sorts with the mouse never sees it. A letter never acts on a
/// row out of sight: once the person has scrolled it away, the next J or K starts at the first row they see.
///
/// When the chosen row goes, because the person acted on it or read it, the row that takes its place is chosen. When it
/// moves by itself (newer mail came into it, or it was read on the phone), the choice goes with it; when it goes by
/// itself, nothing is chosen until the next J or K. So no letter lands on another mail than the one that was chosen.
@MainActor
@Observable
final class ListCursor {
    /// A row as the keys need it.
    struct Row: Hashable, Sendable {
        /// What opening it opens.
        enum Opens: Hashable, Sendable {
            case mail(String)
            case draft(String)
        }

        let id: ListRowID
        let opens: Opens
        /// Every thread it stands for: a group's all, a draft's none.
        let threads: [String]

        /// The mail it opens; nil for a draft.
        var mail: String? {
            if case .mail(let id) = opens { id } else { nil }
        }
    }

    /// Where the list should scroll to; another with each key.
    struct Reveal: Equatable {
        let id: ListRowID
        /// Nil: only as far as it takes.
        let anchor: UnitPoint?
        let turn: Int
    }

    /// The person's place in the list.
    private struct Spot {
        let row: Row
        let index: Int
        /// The row under it.
        let next: ListRowID?
        /// They opened it or acted on it, so once it goes, the row in its place is theirs (`settle`).
        var left: Bool
        /// The mails of such a row, which went from here.
        let gone: [String]

        init(_ rows: [Row], at index: Int, left: Bool = false, gone: [String] = []) {
            row = rows[index]
            self.index = index
            next = rows.indices.contains(index + 1) ? rows[index + 1].id : nil
            self.left = left
            self.gone = gone
        }
    }

    /// The row drawn as chosen. Never one in a list whose own top says which it is (`atTop`).
    private(set) var chosen: ListRowID?
    private(set) var reveal: Reveal?
    /// The list `rows` are from.
    @ObservationIgnored private(set) var list: ScrollPlaces.Key?
    @ObservationIgnored private(set) var rows: [Row] = []
    @ObservationIgnored private var spot: Spot?
    /// The person's last key chose the spot, and they haven't scrolled since: it is in sight, or on its way there.
    @ObservationIgnored private var held = false
    @ObservationIgnored private var inSight: Set<ListRowID> = []
    /// Which row stands at the list's top now, in a list read one row at a time (the Feed): the one the keys are on
    /// wherever the person has scrolled to.
    @ObservationIgnored private var atTop: (@MainActor () -> ListRowID?)?
    /// Sets where such a list starts when it is shown again, as the keys read on from mail to mail without it. A scroll
    /// there once it is back (`showAgain`) landed on another post now and then: its posts are still finding their
    /// heights.
    @ObservationIgnored private var startsAt: (@MainActor (ListRowID) -> Void)?
    /// Mails an undo brought back, whose row is chosen as soon as the list has it.
    @ObservationIgnored private var awaited: Set<String> = []
    /// How long what the person did to a row may take to show in the list.
    @ObservationIgnored private let settlesAfter: Duration
    @ObservationIgnored private(set) var settling: Task<Void, Never>?

    init(settlesAfter: Duration = .seconds(2)) {
        self.settlesAfter = settlesAfter
    }

    // MARK: What the list says

    /// The rows `list` shows now, in order; the row at its top and how to set where it starts next, in the Feed.
    func show(
        _ rows: [Row], in list: ScrollPlaces.Key, atTop: (@MainActor () -> ListRowID?)? = nil,
        startsAt: (@MainActor (ListRowID) -> Void)? = nil
    ) {
        if list != self.list {
            forget()
            inSight = []
        }
        self.list = list
        self.rows = rows
        self.atTop = atTop
        self.startsAt = startsAt
        let found = rows.firstIndex { !awaited.isDisjoint(with: $0.threads) }
        awaited = []
        if let found { return choose(found) }
        guard let spot else { return }
        guard let (index, isTheirs) = place(of: spot) else { return forget() }
        let moved = rows[index].id != spot.row.id
        self.spot = Spot(
            rows, at: index, left: spot.left && !moved, gone: moved && spot.left ? spot.row.threads : spot.gone)
        guard isTheirs else { return putAway() }
        if chosen != nil { chosen = rows[index].id }
        // The next post comes to the top in the place of the one that went.
        if moved && held && atTop != nil { show(at: index) }
    }

    /// The rows in sight, at least by half.
    func sees(_ ids: some Sequence<ListRowID>) {
        inSight = Set(ids)
    }

    /// The person's own scroll moves the list, by hand or by a key that turns the page.
    func scrolledByHand() {
        held = false
    }

    /// The list starts afresh.
    func forget() {
        spot = nil
        awaited = []
        putAway()
    }

    /// Nothing is chosen; the place stays.
    private func putAway() {
        held = false
        if chosen != nil { chosen = nil }
    }

    /// Where `spot` is in the rows now, and whether the row there is the person's choice: the same mail's, or the one in
    /// the place of a row they left.
    private func place(of spot: Spot) -> (index: Int, isTheirs: Bool)? {
        guard !rows.isEmpty else { return nil }
        if let same = rows.firstIndex(where: { $0.id == spot.row.id }) { return (same, true) }
        if !spot.left, let thread = spot.row.threads.first,
            let moved = rows.firstIndex(where: { $0.threads.contains(thread) })
        {
            return (moved, true)
        }
        let under = spot.next.flatMap { id in rows.firstIndex { $0.id == id } }
        if let under, abs(under - spot.index) <= ScrollPlaces.nearby { return (under, spot.left) }
        return (min(spot.index, rows.count - 1), spot.left)
    }

    /// The person left the spot's row a moment ago. If it is still there once that has had time to show, the row is
    /// theirs again, and the choice goes with it wherever it moves.
    private func settle() {
        settling?.cancel()
        guard spot?.left == true else { return }
        settling = Task { [weak self, settlesAfter] in
            try? await Task.sleep(for: settlesAfter)
            guard !Task.isCancelled else { return }
            self?.spot?.left = false
        }
    }

    // MARK: What the keys ask

    /// The row a letter acts on; nil when none is chosen, or the chosen one is out of sight.
    var target: Row? {
        if held { return spot?.row }
        if let atTop { return atTop().flatMap(row) }
        guard let chosen, inSight.contains(chosen) else { return nil }
        return row(chosen)
    }

    /// Chooses the row `step` places on; with none chosen in sight, the one the person was on, or the first they see.
    /// False at the list's end.
    func move(_ step: Int) -> Bool {
        guard let from = target.flatMap({ index(of: $0.id) }) else {
            guard let start = startIndex else { return false }
            choose(start)
            return true
        }
        guard rows.indices.contains(from + step) else {
            // Back to the start of the first post, which may be scrolled.
            guard atTop != nil, from + step < 0 else { return false }
            choose(0)
            return true
        }
        choose(from + step, moving: step)
        return true
    }

    /// The row `step` places on from the mail that is open, to read next; nil when the list has no more that way.
    func walk(_ step: Int, from threadID: String) -> Row? {
        guard let next = place(step, from: threadID), rows.indices.contains(next) else { return nil }
        choose(next, moving: step)
        startsAt?(rows[next].id)
        return rows[next]
    }

    private func place(_ step: Int, from threadID: String) -> Int? {
        func isOpen(_ index: Int) -> Bool { rows.indices.contains(index) && rows[index].threads.contains(threadID) }
        guard let spot, spot.gone.contains(threadID) else {
            return rows.indices.first(where: isOpen).map { $0 + step }
        }
        // Read, it went to what they have seen while the list was still there: on from where it was.
        let next = step > 0 ? spot.index : spot.index + step
        return isOpen(next) ? next + step : next
    }

    /// A mail was opened: by a key, on the chosen row; or with the mouse, which puts the choice away and keeps the place.
    func opened(_ threadID: String) {
        guard let index = rows.firstIndex(where: { $0.threads.contains(threadID) }) else { return }
        if spot?.row.id != rows[index].id || !held { putAway() }
        // Until the list is back (`showAgain`).
        settling?.cancel()
        spot = Spot(rows, at: index, left: true)
    }

    /// A letter acts on `row`, which may go for it.
    func acted(on row: Row) {
        guard let index = index(of: row.id) else { return }
        spot = Spot(rows, at: index, left: true)
        held = true
        settle()
    }

    /// An undo brought these mails back.
    func returned(_ threads: [String]) {
        if let found = rows.firstIndex(where: { !Set(threads).isDisjoint(with: $0.threads) }) {
            choose(found)
        } else {
            awaited = Set(threads)
        }
    }

    /// Puts the choice away; the place stays. False when none was shown.
    func hide() -> Bool {
        defer { putAway() }
        return chosen != nil
    }

    /// Brings the chosen row back in sight, as the list comes back from a mail; one that starts there (`startsAt`) has
    /// it.
    func showAgain() {
        settle()
        guard held, startsAt == nil, let index = spot.flatMap({ index(of: $0.row.id) }) else { return }
        show(at: index)
    }

    private var startIndex: Int? {
        guard !rows.isEmpty else { return nil }
        if let spot, inSight.contains(spot.row.id) { return index(of: spot.row.id) }
        return rows.firstIndex { inSight.contains($0.id) } ?? spot.flatMap { index(of: $0.row.id) } ?? 0
    }

    private func choose(_ index: Int, moving step: Int = 0) {
        spot = Spot(rows, at: index)
        held = true
        if atTop == nil { chosen = rows[index].id }
        show(at: index, moving: step)
    }

    /// Brings the row into view with the next one that way, so the person sees what comes; the first and the last with
    /// the list's own margin.
    private func show(at index: Int, moving step: Int = 0) {
        let (id, anchor): (ListRowID, UnitPoint?) =
            if atTop != nil {
                (rows[index].id, .top)
            } else if index == 0 {
                (rows[index].id, .bottom)
            } else if index == rows.count - 1 {
                (rows[index].id, .top)
            } else {
                (rows[index + step.signum()].id, nil)
            }
        reveal = Reveal(id: id, anchor: anchor, turn: (reveal?.turn ?? 0) + 1)
    }

    private func row(_ id: ListRowID) -> Row? {
        rows.first { $0.id == id }
    }

    private func index(of id: ListRowID) -> Int? {
        rows.firstIndex { $0.id == id }
    }
}
