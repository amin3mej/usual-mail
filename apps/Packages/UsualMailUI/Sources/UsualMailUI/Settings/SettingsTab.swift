import SwiftUI

/// Settings' tabs, in this order, as small glass capsules at the right of the top row (2026-11-20, the owner's "add tabs
/// also for the settings page, shown on the right side of the top of the container"). The chosen one carries its icon
/// and name; the others their names too while the card has the design's full width, and only their icons in a
/// narrower window (the smallest, 820 × 560, included), the name then a tooltip. On the iPhone the row at the card's
/// foot has room for their icons, and seldom for the chosen one's name too: its page then begins with it
/// (`SettingsPage`). The last one chosen is remembered while the app runs (`Navigation.settingsTab`), not across
/// launches.
enum SettingsTab: String, CaseIterable, Hashable, Sendable {
    case accounts
    case ai
    /// Only with a server that raises them (`shown`).
    case alerts
    case appearance
    /// What each inbox has learned.
    case rules
    case blocked
    case about

    var title: String {
        switch self {
        case .accounts: "Accounts"
        case .ai: "AI"
        case .alerts: "Alerts"
        case .appearance: "Appearance"
        case .rules: "Rules"
        case .blocked: "Blocked"
        case .about: "About"
        }
    }

    var icon: Icon {
        switch self {
        case .accounts: .accounts
        case .ai: .ai
        case .alerts: .alerts
        case .appearance: .appearance
        case .rules: .rules
        case .blocked: .blocked
        case .about: .about
        }
    }

    /// The tabs on a server that raises alerts, or doesn't yet (`MailStore.raisesAlerts`).
    static func shown(alerts: Bool) -> [SettingsTab] {
        allCases.filter { $0 != .alerts || alerts }
    }

    /// Whether the tabs not chosen show their names beside their icons: when the card is the design's full 700 wide
    /// (windows from about 840 wide), or with larger text as much wider as the bar's words are; below that, icons only.
    static func showsNames(cardWidth: CGFloat, at size: DynamicTypeSize = .large) -> Bool {
        cardWidth >= TextSize.grownInBars(MailLayout.designCenter, at: size)
    }

    /// Whether the iPhone's row, `room` wide, has space for this tab's name beside its icon while it is chosen
    /// (`TopBar.fits`).
    @MainActor
    func isNamed(room: CGFloat, alerts: Bool, at size: DynamicTypeSize = .large) -> Bool {
        let row = TopBar.items(place: .settings, reading: false, compact: true, alerts: alerts)
        return BarFit.fits(
            row, room: room, title: { $0 == .settings(self) ? title : nil },
            measures: ControlSize.current.grown(at: size))
    }
}
