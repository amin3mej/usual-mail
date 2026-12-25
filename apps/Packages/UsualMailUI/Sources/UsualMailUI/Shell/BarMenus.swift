import SwiftUI
import UsualMailKit

/// The mail's menu (`…`): why it is here (with, for one the person's agents never see, that they don't, and for one
/// that skipped Screening, its line and the sender's let in and block, docs/contract.md "Skipped Screening"), then
/// answering everyone and passing it on, moving it to the feed or the paper trail, a rule to do that always, everything
/// its sender sent and whether they alert, label and remove, each with its icon.
struct MoreMenu: View {
    let mail: MailThread
    let choose: (ActionInput) -> Void
    @Environment(MailStore.self) private var store
    @Environment(\.taskRows) private var taskRows
    @Environment(\.compose) private var compose
    @Environment(\.openSender) private var openSender
    @Environment(\.openRule) private var openRule
    /// Closes the popover, for a choice that opens something rather than acting on the mail.
    @Environment(\.dismiss) private var dismiss
    @State private var paperTrail = false
    @State private var alerts = false

    /// "Add to Tasks" or "Not a task" (`TaskRules.menuChoice`).
    private var taskChoice: TaskRules.Choice? {
        TaskRules.menuChoice(
            for: mail, index: taskRows, today: CalendarDay(store.now, in: .current), tasks: store.hasTasks)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(verbatim: WhyWords.line(for: mail, rules: store.lists.rules(inbox: mail.inboxId)))
                .sans(10)
                .foregroundStyle(Theme.time)
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
                .fixedSize(horizontal: false, vertical: true)
            if let kept = WhyWords.kept(mail, in: store.lists.inbox(id: mail.inboxId)) {
                Text(verbatim: kept)
                    .sans(10)
                    .foregroundStyle(Theme.time)
                    .padding(.horizontal, 10)
                    .padding(.bottom, 6)
            }
            if let skipped = WhyWords.skipped(mail) {
                // Out of Screening without its sender let in: the line, and the sender's choices Screening offers.
                Text(verbatim: skipped)
                    .sans(10)
                    .foregroundStyle(Theme.time)
                    .padding(.horizontal, 10)
                    .padding(.bottom, 6)
                    .fixedSize(horizontal: false, vertical: true)
                ForEach(WhyWords.senderChoices(mail), id: \.self) { choice in
                    MenuRow(icon: choice.icon, title: choice.senderTitle) {
                        if let input = choice.input { choose(input) }
                    }
                }
            }
            // Replying is a button of its own.
            let answers = store.answers(to: mail).filter { $0 != .reply }
            if let compose, !answers.isEmpty {
                Divider().padding(.vertical, 2)
                ForEach(answers, id: \.self) { answer in
                    MenuRow(icon: answer.icon, title: answer.title) {
                        dismiss()
                        compose(answer.target(threadID: mail.id))
                    }
                }
            }
            Divider().padding(.vertical, 2)
            if mail.answerOwedBy != nil {
                MenuRow(icon: .noReply, title: OwedWords.settled) { choose(.noAnswer) }
            }
            switch taskChoice {
            case .add: MenuRow(icon: .addTask, title: "Add to Tasks") { choose(.task()) }
            case .notTask: MenuRow(icon: .notTask, title: "Not a task") { choose(.notTask) }
            case nil: EmptyView()
            }
            if mail.category != .newsletter {
                MenuRow(icon: .reads, title: "Move to feed") { choose(.categorize(.newsletter)) }
            }
            MenuRow(icon: .receipts, title: "Move to paper trail", trailing: paperTrail ? "⌃" : "⌄") {
                withAnimation(Motion.move) { paperTrail.toggle() }
            }
            if paperTrail {
                Group {
                    if mail.category != .invoice {
                        MenuRow(icon: nil, title: "As an invoice", indent: true) { choose(.categorize(.invoice)) }
                    }
                    if mail.category != .receipt {
                        MenuRow(icon: nil, title: "As a receipt", indent: true) { choose(.categorize(.receipt)) }
                    }
                }
                .transition(.blurReveal)
            }
            if let openRule {
                ForEach(RuleAsk.offers(for: mail, in: store)) { ask in
                    MenuRow(icon: .rules, title: ask.title) {
                        dismiss()
                        openRule(ask)
                    }
                }
            }
            if let openSender, let sender = SenderLink(mail) {
                MenuRow(icon: .sender, title: sender.title) {
                    dismiss()
                    openSender(sender)
                }
            }
            if let choice = SenderAlertsChoice(mail, in: store) {
                MenuRow(icon: .alerts, title: choice.title, trailing: alerts ? "⌃" : "⌄") {
                    withAnimation(Motion.move) { alerts.toggle() }
                }
                if alerts {
                    ForEach(SenderAlertsChoice.options, id: \.self) { option in
                        MenuRow(
                            icon: nil, title: SenderAlertsChoice.title(of: option), indent: true,
                            chosen: option == choice.chosen
                        ) { choice.choose(option, in: store) }
                    }
                    .transition(.blurReveal)
                }
            }
            MenuRow(icon: .label, title: "Label", enabled: false) {}
                .help("Labels aren't in the server's contract yet.")
            Divider().padding(.vertical, 2)
            MenuRow(icon: .remove, title: "Remove") { choose(.trash) }
        }
        .padding(6)
        .grownFrame(width: 250)
    }
}

/// Snooze: when it comes back to Home. At least 260 points wide, and as wide as its longest choice needs, each row
/// as wide as the menu: at a fixed 260, "Tomorrow, if nobody has answered" lost its end (seen 2026-11-28).
struct SnoozeMenu: View {
    let choose: (SnoozeChoice) -> Void
    @State private var now = Date()

    static let minWidth: CGFloat = 260

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            ForEach(SnoozeChoice.choices(now: now)) { choice in
                MenuRow(icon: .snoozed, title: choice.title) { choose(choice) }
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .padding(6)
        .grownFrame(minWidth: Self.minWidth)
        .fixedSize(horizontal: true, vertical: false)
        .onAppear { now = Date() }
    }
}

#if os(macOS)
    extension View {
        /// For a menu in the app's own popover: at the app's text size, and scrolling where that makes it taller than
        /// the window.
        func popoverMenu() -> some View { modifier(PopoverMenu()).presentedTextSize() }
    }

    private struct PopoverMenu: ViewModifier {
        @Environment(\.dynamicTypeSize) private var textSize
        @Environment(\.windowSize) private var window

        func body(content: Content) -> some View {
            if textSize > .large {
                FittedScroll(cap: max(320, window.height - 2 * MailLayout.gap), gutter: 0) { content }
            } else {
                content
            }
        }
    }
#endif

#if os(iOS)
    /// On the iPhone, snooze's and more's choices as the system's menu, in its type, icons and dividers (the owner's
    /// words of 2026-11-25: "this menu does not look native"): snooze's times; or why the mail is here as the menu's
    /// title (with, for one the person's agents never see, that they don't, and for one that skipped Screening, its
    /// line and the sender's let in and block, docs/contract.md), then answering it, moving it to the feed, the paper
    /// trail as a submenu (as an invoice, as a receipt), a rule to do that always, everything its sender sent, whether
    /// they alert as another submenu, label (not yet), and remove, in red, apart. The Mac keeps its popovers
    /// (`SnoozeMenu`, `MoreMenu`).
    struct PhoneBarMenu: View {
        let action: BarAction
        let mail: MailThread
        let now: Date
        let choose: (ActionInput) -> Void
        @Environment(MailStore.self) private var store
        @Environment(\.taskRows) private var taskRows
        @Environment(\.compose) private var compose
        @Environment(\.openSender) private var openSender
        @Environment(\.openRule) private var openRule

        /// "Add to Tasks" or "Not a task" (`TaskRules.menuChoice`).
        private var taskChoice: TaskRules.Choice? {
            TaskRules.menuChoice(
                for: mail, index: taskRows, today: CalendarDay(now, in: .current), tasks: store.hasTasks)
        }

        var body: some View {
            if action == .snooze {
                ForEach(SnoozeChoice.choices(now: now)) { choice in
                    item(choice.title, icon: .snoozed) { choose(choice.input) }
                }
            } else {
                let title = WhyWords.title(
                    for: mail, rules: store.lists.rules(inbox: mail.inboxId), in: store.lists.inbox(id: mail.inboxId))
                let choices = WhyWords.senderChoices(mail)
                // Replying is a button of its own (`ReplyButton`).
                let answers = store.answers(to: mail).filter { $0 != .reply }
                if let compose, !answers.isEmpty {
                    Section {
                        ForEach(answers, id: \.self) { answer in
                            item(answer.title, icon: answer.icon) { compose(answer.target(threadID: mail.id)) }
                        }
                    }
                }
                if !choices.isEmpty {
                    // Out of Screening without its sender let in: the sender's choices Screening offers, under why.
                    Section(title) {
                        ForEach(choices, id: \.self) { choice in
                            item(choice.senderTitle, icon: choice.icon, destructive: choice == .block) {
                                if let input = choice.input { choose(input) }
                            }
                        }
                    }
                    Section { moves }
                } else {
                    Section(title) { moves }
                }
                Section {
                    item("Remove", icon: .remove, destructive: true) { choose(.trash) }
                }
            }
        }

        /// While its answer is owed, that none is needed; on a server with Tasks, adding it or taking it off; moving it
        /// to the feed or the paper trail; label, not yet.
        @ViewBuilder private var moves: some View {
            if mail.answerOwedBy != nil { item(OwedWords.settled, icon: .noReply) { choose(.noAnswer) } }
            switch taskChoice {
            case .add: item("Add to Tasks", icon: .addTask) { choose(.task()) }
            case .notTask: item("Not a task", icon: .notTask) { choose(.notTask) }
            case nil: EmptyView()
            }
            if mail.category != .newsletter {
                item("Move to feed", icon: .reads) { choose(.categorize(.newsletter)) }
            }
            Menu {
                if mail.category != .invoice {
                    Button("As an invoice") { choose(.categorize(.invoice)) }
                }
                if mail.category != .receipt {
                    Button("As a receipt") { choose(.categorize(.receipt)) }
                }
            } label: {
                Text("Move to paper trail")
                Icon.receipts.menuImage
            }
            if let openRule {
                ForEach(RuleAsk.offers(for: mail, in: store)) { ask in
                    item(ask.title, icon: .rules) { openRule(ask) }
                }
            }
            if let openSender, let sender = SenderLink(mail) {
                item(sender.title, icon: .sender) { openSender(sender) }
            }
            if let choice = SenderAlertsChoice(mail, in: store) { SenderAlertsMenu(choice: choice) }
            // Labels aren't in the server's contract yet.
            item("Label", icon: .label) {}.disabled(true)
        }

        private func item(
            _ title: String, icon: Icon, destructive: Bool = false, action: @escaping () -> Void
        ) -> some View {
            Button(role: destructive ? .destructive : nil, action: action) {
                Text(title)
                icon.menuImage
            }
        }
    }
#endif

/// One line of a menu: an icon, its words, and a soft highlight under the pointer.
struct MenuRow: View {
    let icon: Icon?
    let title: String
    var trailing: String? = nil
    var indent = false
    var chosen = false
    var enabled = true
    let action: () -> Void
    @State private var hovering = false
    @Grown private var iconSide: CGFloat = 16

    var body: some View {
        Button(action: action) {
            HStack(spacing: 8) {
                if let icon {
                    icon.view()
                } else {
                    Color.clear.frame(width: iconSide, height: iconSide)
                }
                Text(title)
                    .sans(12)
                    .foregroundStyle(Theme.ink)
                    .lineLimit(1)
                Spacer(minLength: 8)
                if let trailing {
                    Text(trailing)
                        .sans(10)
                        .foregroundStyle(Theme.time)
                }
                if chosen {
                    Text(verbatim: "✓")
                        .sans(11)
                        .foregroundStyle(Theme.ink)
                }
            }
            // An indented one starts where its menu's own words do.
            .padding(.leading, indent ? 10 + iconSide + 8 : 10)
            .padding(.trailing, 10)
            .grownFrame(height: 28)
            .contentShape(Rectangle())
            .background(
                hovering && enabled ? Color.black.opacity(0.05) : .clear, in: RoundedRectangle(cornerRadius: 8))
        }
        .buttonStyle(PlainControlStyle())
        .disabled(!enabled)
        .accessibilityAddTraits(chosen ? .isSelected : [])
        .opacity(enabled ? 1 : 0.4)
        .onHover { hovering = $0 }
        .animation(.easeOut(duration: 0.12), value: hovering)
    }
}

/// When a snoozed mail comes back: later today, tomorrow morning, at the weekend, next week, or tomorrow if nobody
/// has answered by then.
struct SnoozeChoice: Identifiable, Equatable {
    let title: String
    let at: Date
    var ifNoReply: Bool? = nil

    /// What choosing it does, wherever it is offered (the mail page's snooze, the row's menu, a swipe).
    var input: ActionInput { .comeBack(at: at, ifNoReply: ifNoReply) }

    var id: String { "\(title)\(at.timeIntervalSince1970)" }

    static func choices(now: Date, calendar: Calendar = .current) -> [SnoozeChoice] {
        func at(_ hour: Int, daysAhead: Int) -> Date? {
            guard let day = calendar.date(byAdding: .day, value: daysAhead, to: calendar.startOfDay(for: now)) else {
                return nil
            }
            return calendar.date(bySettingHour: hour, minute: 0, second: 0, of: day)
        }
        var choices: [SnoozeChoice] = []
        if let evening = at(18, daysAhead: 0), evening.timeIntervalSince(now) > 3600 {
            choices.append(SnoozeChoice(title: "Later today, 18:00", at: evening))
        }
        if let tomorrow = at(8, daysAhead: 1) {
            choices.append(SnoozeChoice(title: "Tomorrow, 08:00", at: tomorrow))
        }
        let weekday = calendar.component(.weekday, from: now)  // 1 is Sunday, 7 Saturday
        if weekday != 7 && weekday != 1, let saturday = at(9, daysAhead: 7 - weekday) {
            choices.append(SnoozeChoice(title: "This weekend, Saturday 09:00", at: saturday))
        }
        if let monday = at(8, daysAhead: weekday == 1 ? 1 : 9 - weekday) {
            choices.append(SnoozeChoice(title: "Next week, Monday 08:00", at: monday))
        }
        if let tomorrow = at(8, daysAhead: 1) {
            choices.append(SnoozeChoice(title: "Tomorrow, if nobody has answered", at: tomorrow, ifNoReply: true))
        }
        return choices
    }
}
