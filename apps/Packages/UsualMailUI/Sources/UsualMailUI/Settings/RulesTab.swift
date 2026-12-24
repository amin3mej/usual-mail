import SwiftUI
import UsualMailKit

/// Settings' Rules tab: what each inbox has learned, one page per company (the owner's words of 2026-12-23: "one page
/// per company that lists what it has learned"), every rule a plain sentence with who made it and how much it sorted.
/// An agent's suggestions come first, to use or dismiss; then the rules in the order the server checks them, each with
/// its switch. Pressing one opens it, to change or remove it (`RuleSheet`). A chosen profile shows only its own.
struct RulesTab: View {
    let inboxId: String?
    @Environment(MailStore.self) private var store
    @State private var ask: RuleAsk?

    var body: some View {
        let inboxes = store.lists.inboxes.filter { inboxId == nil || $0.id == inboxId }
        SettingsView.page(.rules) {
            ForEach(inboxes) { inbox in
                let rules = RulesInOrder(store.lists.rules(inbox: inbox.id))
                SettingsView.group(inbox.name, footer: RulesTabWords.footer(under: inbox, of: inboxes)) {
                    if rules.isEmpty {
                        SettingsView.words(RulesTabWords.none(makes: store.makesRules))
                            .transition(.blurReveal)
                    }
                    ForEach(rules.suggested + rules.kept) { rule in
                        RuleRow(rule: rule) { ask = .change(rule, mail: nil) }
                            .transition(.blurReveal)
                    }
                }
            }
        }
        .animation(Motion.move, value: inboxes.flatMap { store.lists.rules(inbox: $0.id) })
        .ruleSheet($ask)
    }
}

/// An inbox's rules as its page lists them.
struct RulesInOrder: Equatable {
    /// An agent's that nobody has turned on.
    let suggested: [Rule]
    /// The others as the server checks them: the person's own, then the agents', each newest first.
    let kept: [Rule]

    /// `rules` are oldest first, as the copy keeps them.
    init(_ rules: [Rule]) {
        let newest = rules.reversed()
        suggested = newest.filter(\.isSuggestion)
        kept = newest.filter(\.isOwn) + newest.filter { !$0.isOwn && !$0.isSuggestion }
    }

    var isEmpty: Bool { suggested.isEmpty && kept.isEmpty }
}

/// One rule: its sentence, who made it and how much it sorted, and its switch; a suggestion's two answers instead.
struct RuleRow: View {
    let rule: Rule
    let open: () -> Void
    @Environment(MailStore.self) private var store
    /// What the switch was put to, until the server has answered.
    @State private var asked: Bool?
    @State private var refusal: String?
    @State private var isAsking = false

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .center, spacing: 12) {
                Button(action: open) { words }
                    .buttonStyle(PlainControlStyle())
                    .accessibilityHint("Opens it to change")
                if !rule.isSuggestion {
                    Toggle(
                        rule.text, isOn: Binding(get: { asked ?? rule.enabled }, set: { on in turn(on) })
                    )
                    .labelsHidden()
                    .toggleStyle(.switch)
                    #if os(macOS)
                        .controlSize(.small)
                    #endif
                    .pointer()
                }
            }
            if rule.isSuggestion { answers }
            if let refusal {
                SettingsView.refusal(refusal)
                    .transition(.blurReveal)
            }
        }
        .padding(.vertical, 4)
        .animation(Motion.reveal, value: refusal)
    }

    private var words: some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(verbatim: rule.text)
                .font(Theme.sans(SettingsType.body))
                .foregroundStyle(asked ?? rule.enabled || rule.isSuggestion ? Theme.ink : Theme.secondary)
                .lineLimit(6)
            Text(verbatim: RulesTabWords.note(rule))
                .font(Theme.sans(SettingsType.note))
                .foregroundStyle(Theme.time)
        }
        .multilineTextAlignment(.leading)
        .fixedSize(horizontal: false, vertical: true)
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentShape(Rectangle())
    }

    private var answers: some View {
        HStack(spacing: 8) {
            Button("Use this rule") { turn(true) }
            Button("Dismiss") { isAsking = true }
                .question(RuleSheetWords.question(rule), isPresented: $isAsking) {
                    refusal = nil
                    Task { refusal = await store.deleteRule(rule) }
                }
        }
        .buttonStyle(.bordered)
        .tint(Theme.ink)
        #if os(macOS)
            .controlSize(.small)
        #endif
        .disabled(asked != nil)
        .pointer()
    }

    private func turn(_ on: Bool) {
        (asked, refusal) = (on, nil)
        Task {
            refusal = await store.setRule(rule, enabled: on)
            asked = nil
        }
    }
}

/// What the Rules tab says; the dashboard's words where it says the same.
enum RulesTabWords {
    static let how = [
        "New mail is sorted by the first rule that fits it, from the top, before the AI reads it.",
        "Open a rule to change or remove it.",
    ]

    /// How they work, once: under the last inbox shown.
    static func footer(under inbox: Inbox, of inboxes: [Inbox]) -> [String] {
        inbox.id == inboxes.last?.id ? how : []
    }

    /// `makes`: a mail's menus can make one.
    static func none(makes: Bool) -> String {
        makes
            ? "Nothing yet. Any mail's menu can make a rule for its sender, and moving a mail elsewhere may bring the "
                + "question whether to always do that."
            : "Nothing yet. Moving a mail elsewhere may bring the question whether to always do that."
    }

    /// "You made it · Used 14 times".
    static func note(_ rule: Rule) -> String { "\(maker(rule)) · \(used(rule.hits))" }

    static func maker(_ rule: Rule) -> String {
        if case .agent(_, let name) = rule.createdBy, !name.isEmpty { return "\(name) suggested it" }
        return switch rule.source {
        case .correction: "You taught it by correcting"
        case .agent: "An agent suggested it"
        default: "You made it"
        }
    }

    private static func used(_ times: Int) -> String {
        switch times {
        case 0: "Not used yet"
        case 1: "Used once"
        default: "Used \(times) times"
        }
    }
}
