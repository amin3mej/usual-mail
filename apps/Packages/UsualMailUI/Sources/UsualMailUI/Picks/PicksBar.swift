import SwiftUI
import UsualMailDesign
import UsualMailKit

/// The window's row of capsules while mails are picked (`ListPicks`), in the tabs' place: how many, with an x that lets
/// them go; all of them; and at the right what to do to them, mark them read, move them to the trash, archive them, and
/// the rest in a menu. Mails from people who wait in Screening are let in or blocked instead.
struct PicksBar: View {
    let count: Int
    /// Whether they are every one the list has.
    let isAll: Bool
    let picked: PickedMails
    /// The iPhone's row, at the foot of the card.
    var compact = false
    let now: Date
    /// What the menu offers (`RowMenu.items(for:beside:)`).
    let menu: [RowMenu.Item]
    let clear: () -> Void
    let pickAll: () -> Void
    let act: (ActionInput) -> Void
    @State private var showsMenu = false

    var body: some View {
        GlassEffectContainer(spacing: ControlSize.spacing) {
            HStack(spacing: ControlSize.spacing) {
                Button(action: clear) {
                    PicksCapsule(icon: .close, title: Self.words(count, compact: compact))
                }
                .buttonStyle(PlainControlStyle())
                .keyboardShortcut(.cancelAction)
                .tooltip("Let them go (Esc)")
                .accessibilityLabel("\(count) selected. Cancel")
                .largeContent("\(count) selected. Cancel", .close)
                if !isAll {
                    Button(action: pickAll) {
                        PicksCapsule(icon: .select, title: compact ? nil : Self.all)
                    }
                    .buttonStyle(PlainControlStyle())
                    .tooltip(compact ? nil : "Every mail in this list (⌘A)")
                    .accessibilityLabel(Self.all)
                    .largeContent(Self.all, .select)
                    .transition(.glassPop)
                }
                Spacer(minLength: 0)
                ForEach(picked.actions, id: \.self) { action in
                    if action == .more { more } else { button(action) }
                }
            }
        }
        .frame(height: ControlSize.height)
        .animation(Motion.move, value: isAll)
        .animation(Motion.reveal, value: count)
        .barTextSize()
    }

    static let all = "Select all"

    /// "14 selected", or on the iPhone the number alone, so the row keeps room for the buttons.
    static func words(_ count: Int, compact: Bool) -> String {
        guard compact else { return "\(count) selected" }
        return count < 1_000
            ? "\(count)" : count.formatted(.number.notation(.compactName).locale(Locale(identifier: "en")))
    }

    /// Lit where it is the way back, as an open mail's is (`TopBar`).
    private func button(_ action: BarAction) -> some View {
        let button = picked.button(for: action, now: now)
        let icon = button.input == .unread ? .markUnread : action.icon
        let letter = button.input == .unread ? "⇧U" : action.letter(chosen: button.chosen)
        return Button {
            if let input = button.input { act(input) }
        } label: {
            PicksCapsule(icon: icon, lit: button.chosen)
        }
        .buttonStyle(PlainControlStyle())
        .keyTooltip(button.title, letter)
        .accessibilityLabel(button.title)
        .largeContent(button.title, icon)
    }

    /// The system's menu on the iPhone, the app's own popover on the Mac, as an open mail's.
    @ViewBuilder private var more: some View {
        let title = BarAction.more.title
        #if os(iOS)
            Menu {
                RowMenuItems(items: menu, act: act)
            } label: {
                PicksCapsule(icon: .more)
            }
            .menuOrder(.fixed)
            .buttonStyle(.plain)
            .accessibilityLabel(title)
        #else
            Button {
                showsMenu = true
            } label: {
                PicksCapsule(icon: .more)
            }
            .buttonStyle(PlainControlStyle())
            .tooltip(showsMenu ? nil : title)
            .accessibilityLabel(title)
            .popover(isPresented: $showsMenu, arrowEdge: .bottom) {
                PicksMoreMenu(items: menu, stack: picked.mails.first?.stack) { action in
                    showsMenu = false
                    act(action)
                }
                .popoverMenu()
            }
        #endif
    }
}

/// One capsule of the row, as the bar's others are (`TopBar.capsule`).
private struct PicksCapsule: View {
    let icon: Icon
    var title: String? = nil
    var lit = false

    var body: some View {
        HStack(spacing: 6) {
            icon.view(size: ControlSize.icon, tint: icon.isGrey ? Theme.icon : nil)
                .id(icon)
                .transition(.blurReveal)
            if let title {
                Text(verbatim: title)
                    .sans(ControlSize.text)
                    .foregroundStyle(Theme.ink)
                    .monospacedDigit()
                    .fixedSize()
                    .contentTransition(.numericText())
            }
        }
        .animation(Motion.reveal, value: icon)
        .capsuleInset()
        .glassControl(selected: !lit, lit: lit)
        .contentShape(Capsule())
    }
}

/// The menu beside the bar's buttons on the Mac: the picked mails' choices with their icons, a menu inside it unfolding
/// in place, as the open mail's does (`MoreMenu`).
struct PicksMoreMenu: View {
    let items: [RowMenu.Item]
    /// The stack they are all on, where the menu offers to take them off it.
    let stack: Stack?
    let act: (ActionInput) -> Void
    @State private var unfolded: Set<String> = []

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            ForEach(Array(items.enumerated()), id: \.offset) { _, item in
                switch item {
                case .act(let title, let input, _):
                    let icon: Icon? = input == .unstack ? (stack == .setAside ? .pinned : .toReply) : Icon(for: input)
                    MenuRow(icon: icon, title: title) { act(input) }
                case .menu(let title, let choices):
                    let open = unfolded.contains(title)
                    MenuRow(icon: Self.icon(of: choices), title: title, trailing: open ? "⌃" : "⌄") {
                        withAnimation(Motion.move) { unfolded.formSymmetricDifference([title]) }
                    }
                    if open {
                        ForEach(Array(choices.enumerated()), id: \.offset) { _, choice in inner(choice) }
                            .transition(.blurReveal)
                    }
                case .divider: Divider().padding(.vertical, 2)
                case .open, .select, .sender, .rule, .pick, .alerts: EmptyView()
                }
            }
        }
        .padding(6)
        .grownFrame(width: 260)
    }

    @ViewBuilder private func inner(_ item: RowMenu.Item) -> some View {
        switch item {
        case .act(let title, let input, _): MenuRow(icon: nil, title: title, indent: true) { act(input) }
        case .pick(let title, let input, let current):
            MenuRow(icon: nil, title: title, indent: true, chosen: current) { if !current { act(input) } }
        default: EmptyView()
        }
    }

    /// A menu's icon: the snoozes', or where its first choice moves mail.
    private static func icon(of choices: [RowMenu.Item]) -> Icon {
        if case .act(_, let input, _)? = choices.first { Icon(for: input) ?? .label } else { .inbox }
    }
}

extension Icon {
    /// The icon an action has in the app's own menus; nil for one that is in none.
    init?(for action: ActionInput) {
        switch action {
        case .stack(.replyLater): self = .toReply
        case .stack(.setAside): self = .pinned
        case .comeBack, .cancelComeBack: self = .snoozed
        case .noAnswer: self = .noReply
        case .task: self = .addTask
        case .notTask: self = .notTask
        case .allowSender: self = .letIn
        case .blockSender: self = .block
        case .done, .notDone: self = .archive
        case .read: self = .markRead
        case .unread: self = .markUnread
        case .trash: self = .remove
        default: return nil
        }
    }
}
