import SwiftUI
import UsualMailDesign
import UsualMailKit

/// Settings: the page of the tab chosen in its row (`SettingsTab`): Accounts, AI, Alerts, Appearance, Rules, Blocked or
/// About. Its tab says which it is, so a page carries no title of its own, unless the iPhone's row has no room for the
/// name (`SettingsPage`). Each is a form of sections (the owner's words of 2026-11-25: "the
/// settings pages are not structured both in mac and iphone ... no good data architecture"): a section's title over
/// its rows, each row a name at the left and its value or control at the right, and under the section a quiet line
/// where a setting needs one. The system draws the form each platform's way (`page`): on the Mac as System Settings
/// does, in grouped boxes; on the iPhone as an iPhone's settings are, inset rows a finger can press, with full-size
/// switches, menus and whole-row buttons (the owner's: "the buttons and controls in iphone should be mobile friendly
/// and should be different than mac os"). Each page starts at the top.
struct SettingsView: View {
    let session: AppSession
    let tab: SettingsTab
    /// The active profile, which the Rules and Blocked tabs follow: nil, every inbox, as Settings is a stack of its own
    /// that no profile scopes.
    let inboxId: String?
    /// The Gmail inbox the Accounts tab signs in with Google again as it opens (`Navigation.accountsSignIn`).
    var accountsSignIn: String? = nil
    /// The Accounts tab took that sign-in (`Navigation.accountsSignInStarted`).
    var accountsSignInStarted: @MainActor () -> Void = {}

    var body: some View {
        page
            // The icon buttons' tooltips, drawn over the page so neither the rows below nor its edge cut them off.
            .hostsTooltips()
            .id(tab)
            .transition(.blurReveal)
            .revealOnAppear()
    }

    @ViewBuilder private var page: some View {
        switch tab {
        case .accounts: AccountsTab(session: session, signingIn: accountsSignIn, started: accountsSignInStarted)
        case .ai: AITab()
        case .alerts: AlertsTab()
        case .appearance: AppearanceTab()
        case .rules: RulesTab(inboxId: inboxId)
        case .blocked: BlockedTab(inboxId: inboxId)
        case .about: AboutTab()
        }
    }

    /// Whether the AI works, and how much it still has to do.
    static func aiWords(_ status: AiStatus) -> String {
        let state = status.state == .working ? "Working." : AIWords.sentence(for: status)
        return [state, AIWords.waiting(status.pending)].compactMap(\.self).joined(separator: " ")
    }

    /// A `tab`'s page, or a sheet's (`SettingsPage`).
    static func page(_ tab: SettingsTab? = nil, @ViewBuilder _ content: () -> some View) -> some View {
        SettingsPage(tab: tab, content: content())
    }

    /// One section: its title, its rows, and under them `footer`'s quiet lines.
    static func group(_ title: String?, footer: [String] = [], @ViewBuilder _ content: () -> some View) -> some View {
        Section {
            content()
        } header: {
            if let title {
                Text(verbatim: title)
                    .sans(SettingsType.header, weight: .semibold)
                    .foregroundStyle(SettingsType.headerInk)
                    .textCase(nil)
            }
        } footer: {
            if !footer.isEmpty {
                VStack(alignment: .leading, spacing: 4) {
                    ForEach(footer, id: \.self) { note($0) }
                }
            }
        }
    }

    /// A row of a name and its value: the name in ink at the left, the value in grey at the right, selectable.
    static func row(_ name: String, value: String) -> some View {
        LabeledContent {
            Text(verbatim: value)
                .rowValue()
                .textSelection(.enabled)
        } label: {
            Text(verbatim: name)
                .foregroundStyle(Theme.ink)
        }
    }

    /// A row's action: a whole row on the iPhone, in the tint or red for a `destructive` one; the Mac's button.
    static func action(
        _ title: String, icon: String? = nil, destructive: Bool = false, action: @escaping () -> Void
    ) -> some View {
        Button(role: destructive ? .destructive : nil, action: action) {
            if let icon {
                Label(title, systemImage: icon)
            } else {
                Text(verbatim: title)
            }
        }
        #if os(macOS)
            // What a form gives a button of its own accord, with words that grow.
            .borderedButton()
        #endif
        .pointer()
    }

    /// Words in a row, in grey.
    static func words(_ text: String) -> some View {
        Text(verbatim: text)
            .sans(SettingsType.body)
            .foregroundStyle(Theme.secondary)
            .fixedSize(horizontal: false, vertical: true)
    }

    /// One quiet line of explanation, in the time colour.
    static func note(_ text: String) -> some View {
        Text(verbatim: text)
            .sans(SettingsType.note)
            .foregroundStyle(Theme.time)
            .fixedSize(horizontal: false, vertical: true)
    }

    /// Words saying why something was refused, in red.
    static func refusal(_ text: String) -> some View {
        Text(verbatim: text)
            .sans(SettingsType.note)
            .foregroundStyle(UsualColor.danger)
            .fixedSize(horizontal: false, vertical: true)
    }

    /// A link-style button in a row's text.
    static func link(_ title: String, size: CGFloat = SettingsType.body, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            // On the words: the iPhone's style centres the lines of a label that says nothing itself.
            Text(verbatim: title)
                .sans(size)
                .multilineTextAlignment(.leading)
        }
        .linkStyle()
        .pointer()
    }
}

extension View {
    /// A row's value, in grey at its right end; the iPhone puts it under the row's name at the accessibility sizes, and
    /// there its lines begin where the name does.
    func rowValue() -> some View { modifier(RowValue()) }
}

private struct RowValue: ViewModifier {
    @Environment(\.dynamicTypeSize) private var textSize

    func body(content: Content) -> some View {
        content
            .foregroundStyle(Theme.secondary)
            #if os(iOS)
                .multilineTextAlignment(textSize.isAccessibilitySize ? .leading : .trailing)
            #else
                .multilineTextAlignment(.trailing)
            #endif
    }
}

/// A page of settings: its sections in a grouped form, on the ground it lies on, scrolling. On the iPhone a tab's
/// begins with the tab's name when the row at the card's foot has no room for it (`SettingsTab.isNamed`): with seven of
/// them, an icon alone would have to say where one is.
private struct SettingsPage<Content: View>: View {
    /// Nil in a sheet, which has a title.
    let tab: SettingsTab?
    let content: Content
    #if os(iOS)
        @Environment(MailStore.self) private var store
        @Environment(\.windowSize) private var window
        @Environment(\.dynamicTypeSize) private var textSize

        private var isNamed: Bool {
            let room = window.width - 2 * PhoneLayout.barMargin
            return tab?.isNamed(room: room, alerts: store.raisesAlerts, at: textSize) ?? true
        }
    #endif

    var body: some View {
        Form {
            #if os(iOS)
                if let tab, !isNamed {
                    Section {
                    } header: {
                        Text(verbatim: tab.title)
                            .sans(SettingsType.title, weight: .medium)
                            .foregroundStyle(Theme.ink)
                            .textCase(nil)
                            .accessibilityAddTraits(.isHeader)
                    }
                }
            #endif
            content
        }
        .formStyle(.grouped)
        .scrollContentBackground(.hidden)
        .scrollIndicators(.never)
        .sans(SettingsType.body)
        .systemControls()
        #if os(iOS)
            // The first section's title as far below the pane's top as the others are below the section before (the
            // owner's words of 2026-11-25: "the sections title should have more top padding").
            .contentMargins(.top, SettingsType.firstSectionRoom, for: .scrollContent)
        #endif
    }
}

/// Settings' type: on the Mac the app's 12 points, notes 10, titles 12 in ink; on the iPhone a phone's reading sizes,
/// rows 15, notes and titles 13, titles in grey as an iPhone's section titles are.
enum SettingsType {
    #if os(iOS)
        static let body: CGFloat = 15
        static let note: CGFloat = 13
        static let header: CGFloat = 13
        static let headerInk = Theme.secondary
        /// A page's own name.
        static let title: CGFloat = 22
        /// Above the first section, on top of the form's own few points.
        static let firstSectionRoom: CGFloat = 20
    #else
        static let body: CGFloat = 12
        static let note: CGFloat = 10
        static let header: CGFloat = 12
        static let headerInk = Theme.ink
    #endif
}
