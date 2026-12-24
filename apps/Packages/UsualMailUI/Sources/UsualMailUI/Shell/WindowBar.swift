import SwiftUI
import UsualMailKit

/// The window's row of capsules, above the card on the Mac and at its foot on the iPhone (`compact`). Outside the mail
/// stack, and on search over it, the tabs and the screening capsule blur out as the person left them
/// (`Navigation.mailPlace`), and the stack's own row blurs in over them (`TopBar`): To reply's, Pinned's, Snoozed's or
/// the Inbox page's title, Settings' tabs, or search's or a sender's page's capsule back; with a mail open, back to the
/// list with the mail's actions. The hidden row is disabled, so its buttons and Esc do nothing. On the iPhone it
/// measures the room it has, so a chosen tab is named only when it fits (`BarFit`), and the row of tabs holds two sets
/// (`TabSet`): it shows on To reply, Pinned, Snoozed, Drafts and the Inbox page too, where they are tabs of the second
/// set, and only search, a sender's page and Settings draw their own rows over it. While mails are picked, the row is
/// theirs (`PicksBar`).
struct WindowBar: View {
    @Binding var nav: Navigation
    /// How many wait in Screening, in the mail stack's profile.
    let screeningCount: Int
    var namesSettingsTabs = true
    var compact = false
    /// On the iPhone, the tabs holding mail not seen yet (`TabNews`).
    var dots: Set<Tab> = []
    /// On the iPhone, the set of tabs showing (`TabSets`); nil on the Mac.
    var tabSet: TabSet? = nil
    /// On the iPhone, turns to the other set.
    var turn: () -> Void = {}
    let back: () -> Void
    /// Does what the person chose to the open mail.
    let act: (ActionInput, String) -> Void
    @Environment(MailStore.self) private var store
    @Environment(\.listPicks) private var picks
    @Environment(\.taskRows) private var taskRows
    /// On the iPhone, the row's width.
    @State private var room: CGFloat?

    var body: some View {
        let open = store.openMail(nav.reading)
        let act: (ActionInput) -> Void = { action in
            if let reading = nav.reading { self.act(action, reading) }
        }
        // The row of tabs: the mail stack's, and on the iPhone To reply's, Pinned's, Snoozed's and the Inbox page's too.
        let tabs = tabSet == nil ? nav.showsTabs : TabSet.showsRow(nav)
        let drafts = store.lists.drafts(inbox: nil).count
        let picking = picks?.isPicking == true
        ZStack(alignment: .leading) {
            TopBar(
                place: tabSet == nil ? $nav.mailPlace : rowPlace, screeningCount: screeningCount,
                mail: tabs ? open : nil, hidden: !tabs || picking, compact: compact, tasks: store.hasTasks, room: room,
                now: store.now, dots: dots, tabSet: tabSet, counts: store.counts, drafts: drafts, turn: turn,
                back: back, act: act)
            TopBar(
                place: .constant(tabs ? .inbox : nav.place), screeningCount: 0,
                mail: tabs ? nil : open, returnTitle: nav.returnTitle, hidden: tabs || picking,
                settingsTab: $nav.settingsTab, namesSettingsTabs: namesSettingsTabs, compact: compact,
                alerts: store.raisesAlerts, room: room, now: store.now, back: back, act: act)
            if let picks, picking { bar(for: picks).transition(.opacity) }
        }
        .animation(picking ? Motion.reveal : Motion.leave, value: picking)
        .frame(maxWidth: compact ? .infinity : nil, alignment: .leading)
        .onGeometryChange(for: CGFloat.self) {
            $0.size.width
        } action: { width in
            if compact { room = width }
        }
    }

    private func bar(for picks: ListPicks) -> some View {
        let picked = PickedMails(picks.mails(in: store))
        return PicksBar(
            count: picks.picked.count, isAll: picks.isAll, picked: picked, compact: compact, now: store.now,
            menu: RowMenu.items(for: picked, beside: true, now: store.now, tasks: store.hasTasks, index: taskRows),
            clear: { picks.clear() }, pickAll: { picks.pickAll() },
            act: { picks.act($0, in: store, index: taskRows) })
    }

    /// The iPhone's row of tabs' page (`TabSet.rowPlace`); a tab pressed shows its page from any stack
    /// (`Navigation.show`).
    private var rowPlace: Binding<Place> {
        Binding(get: { TabSet.rowPlace(nav) }, set: { nav.show($0) })
    }
}
