import SwiftUI
import UsualMailKit

/// What the sheet for a rule is opened for (`RuleSheet`).
enum RuleAsk: Hashable, Identifiable {
    /// A new one for a sender, from one of their mails or from their page.
    case new(SenderLink, mail: MailThread?)
    /// One to change, from Settings or from a mail it sorted.
    case change(Rule, mail: MailThread?)

    var id: String {
        switch self {
        case .new(let sender, _): "new \(sender.key.inboxId) \(sender.key.address)"
        case .change(let rule, _): rule.id
        }
    }

    /// In a mail's menus.
    var title: String {
        switch self {
        case .new: "Always do this for this sender…"
        case .change: "Change this rule…"
        }
    }

    /// What a mail's menus offer: to change the rule that sorted it, and to make one for its sender, unless they are
    /// one and the same. Nobody makes a rule for a sender who still waits to be let in.
    @MainActor
    static func offers(for mail: MailThread, in store: MailStore) -> [RuleAsk] {
        guard !mail.screened else { return [] }
        var sorted: Rule?
        if case .rule(let id)? = mail.categorizedByActor {
            sorted = store.lists.rules(inbox: mail.inboxId).first { $0.id == id }
        }
        let sender = SenderLink(mail).flatMap { sorted?.match == RuleMatch(from: $0.key.address) ? nil : $0 }
        return [sorted.map { .change($0, mail: mail) }, sender.map { .new($0, mail: mail) }].compactMap(\.self)
    }

    @MainActor
    func form(in store: MailStore) -> RuleForm {
        switch self {
        case .new(let sender, let mail): RuleForm(for: sender.key, name: sender.name, mail: mail, in: store)
        case .change(let rule, let mail): RuleForm(changing: rule, mail: mail)
        }
    }
}

/// Opens the sheet for a rule over what the person is looking at.
struct OpenRuleAction {
    let open: @MainActor (RuleAsk, _ saved: (() -> Void)?) -> Void

    /// `saved` runs once the server has kept the rule.
    @MainActor
    func callAsFunction(_ ask: RuleAsk, saved: (() -> Void)? = nil) { open(ask, saved) }
}

extension EnvironmentValues {
    /// Nil on a server that can't say what a rule would sort (`MailStore.makesRules`), where no mail offers one.
    @Entry var openRule: OpenRuleAction? = nil
}

/// A window whose mails make and change rules.
struct RulesInWindow: ViewModifier {
    @Binding var nav: Navigation
    @Environment(MailStore.self) private var store
    @State private var ask: RuleAsk?
    @State private var saved: (() -> Void)?

    func body(content: Content) -> some View {
        content
            .environment(\.openRule, store.makesRules ? OpenRuleAction { (ask, saved) = ($0, $1) } : nil)
            .ruleSheet($ask) { form in
                saved?()
                if Self.goesBack(after: form, reading: nav.reading) { withAnimation(Motion.move) { nav.back() } }
            }
            .task(id: store.makesRules) {
                if store.makesRules { ask = LaunchOptions.current.rule(in: store) }
            }
    }

    /// Whether the mail being read was archived or thrown away by the rule made from it: back to the list, as after
    /// archiving it by hand.
    static func goesBack(after form: RuleForm, reading: String?) -> Bool {
        form.takesItsMailAway && form.mailID == reading
    }
}

extension View {
    /// The sheet for a rule while `ask` is set. `saved` runs once the server has kept it.
    func ruleSheet(_ ask: Binding<RuleAsk?>, saved: @escaping (RuleForm) -> Void = { _ in }) -> some View {
        modifier(RuleSheetOpening(ask: ask, saved: saved))
    }
}

private struct RuleSheetOpening: ViewModifier {
    @Binding var ask: RuleAsk?
    let saved: (RuleForm) -> Void
    @Environment(MailStore.self) private var store
    @Environment(\.windowSize) private var window

    func body(content: Content) -> some View {
        content.sheet(item: $ask) { opened in
            RuleSheet(opened.form(in: store)) { form in
                // It may have been left while the server was still sorting, and another opened since.
                if ask == opened { ask = nil }
                if let form { saved(form) }
            }
            .environment(store)
            .environment(\.windowSize, window)
            #if os(iOS)
                .presentationDetents([.large])
                .presentationBackground(Color(uiColor: .systemGroupedBackground))
            #endif
        }
    }
}
