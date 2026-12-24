import Foundation
import Testing
import UsualMailKit

@testable import UsualMailUI

/// Settings' tabs, alone at the right of its top row (Settings a stack of its own, owner's words of 2026-11-20): their
/// order, the tab remembered while the app runs, names or icons by the card's width; and the pieces moved into Accounts
/// and AI.
@MainActor
struct SettingsTabsTests {
    @Test func theTabsInTheirOrderAndNoBackCapsule() {
        #expect(
            SettingsTab.allCases.map(\.title)
                == ["Accounts", "AI", "Alerts", "Appearance", "Rules", "Blocked", "About"])
        #expect(
            TopBar.items(place: .settings, reading: false, alerts: true)
                == [
                    .gap, .settings(.accounts), .settings(.ai), .settings(.alerts), .settings(.appearance),
                    .settings(.rules), .settings(.blocked), .settings(.about),
                ])
        // Each has its own icon from the free set, in this package's catalog (`AssetTests` checks they're bundled).
        #expect(Set(SettingsTab.allCases.map(\.icon)).count == 7)
        #expect(
            SettingsTab.allCases.map(\.icon.rawValue) == [
                "user-account", "ai-magic", "notification-01", "paint-board", "filter", "user-block-01",
                "information-circle",
            ])
    }

    @Test func alertsHaveATabOnlyWhereTheServerRaisesThem() {
        #expect(SettingsTab.shown(alerts: true) == SettingsTab.allCases)
        #expect(SettingsTab.shown(alerts: false) == [.accounts, .ai, .appearance, .rules, .blocked, .about])
        #expect(
            TopBar.items(place: .settings, reading: false, compact: true)
                == SettingsTab.shown(alerts: false).map(TopBar.Item.settings))
    }

    @Test func theLastTabIsRememberedWhileTheAppRuns() {
        var nav = Navigation()
        #expect(nav.settingsTab == .accounts)
        nav.press(.settings)
        nav.settingsTab = .blocked
        // Away and back, by the switcher and by the rail: still Blocked.
        nav.choose(profile: nil)
        #expect(nav.place == .tab(.home))
        nav.press(.inbox)
        nav.press(.settings)
        #expect(nav.place == .settings && nav.settingsTab == .blocked)
        // A new launch starts again at Accounts: nothing is kept on disk.
        #expect(Navigation(place: .settings).settingsTab == .accounts)
    }

    @Test func namesWhenTheCardHasRoomIconsInTheSmallestWindow() {
        let smallest = MailLayout(size: CGSize(width: 820, height: 560))
        let design = MailLayout(size: CGSize(width: 1512, height: 982))
        #expect(!SettingsTab.showsNames(cardWidth: smallest.center))
        #expect(SettingsTab.showsNames(cardWidth: design.center))
        // The card reaches the design's width at about 840 wide.
        #expect(SettingsTab.showsNames(cardWidth: MailLayout(size: CGSize(width: 840, height: 600)).center))
        #expect(!SettingsTab.showsNames(cardWidth: MailLayout(size: CGSize(width: 830, height: 600)).center))
    }

    /// The names take the whole of the design's card, so the row's gap gives way (`TopBar`).
    @Test func theirNamesFitTheDesignsCard() {
        #expect(Theme.registerFonts().isEmpty)
        let row = TopBar.items(place: .settings, reading: false, alerts: true).filter { $0 != .gap }
        let names = BarFit.width(row, title: { item in if case .settings(let tab) = item { tab.title } else { nil } })
        // The gap's own spacing beside it stays.
        #expect(names + ControlSize.spacing <= MailLayout.designCenter, "\(names)")
    }

    /// Seven icons take the row, so most pages begin with their name.
    @Test func onTheIPhoneAPageSaysItsNameWhereItsTabHasNoRoomTo() {
        #expect(Theme.registerFonts().isEmpty)
        func named(_ tab: SettingsTab, room: CGFloat, alerts: Bool = true) -> Bool {
            BarFit.fits(
                TopBar.items(place: .settings, reading: false, compact: true, alerts: alerts), room: room,
                title: { $0 == .settings(tab) ? tab.title : nil }, words: { BarFit.measure($0, size: 14) },
                measures: ControlSize.phone)
        }
        // The row has 370 points on a 402-point screen (`PhoneTests`).
        for tab in SettingsTab.allCases {
            #expect(!named(tab, room: 370), "\(tab)")
            #expect(named(tab, room: 440), "\(tab)")
        }
        // Without alerts there is one fewer.
        #expect(named(.ai, room: 370, alerts: false))
    }

    /// The name counts once, for the chosen tab, as wide as it is.
    @Test func aTabIsNamedWhereItsNameFitsBesideTheOthersIcons() {
        #expect(Theme.registerFonts().isEmpty)
        for tab in SettingsTab.allCases {
            let row = TopBar.items(place: .settings, reading: false, compact: true, alerts: true)
            let width = BarFit.width(row, title: { $0 == .settings(tab) ? tab.title : nil })
            #expect(tab.isNamed(room: width, alerts: true) && !tab.isNamed(room: width - 1, alerts: true), "\(tab)")
        }
    }

    /// Seven icons are 356 points wide, 13 more than a 375-point iPhone's row has.
    @Test func onTheNarrowestIPhoneTheTabsStandCloser() {
        func spacing(room: CGFloat, alerts: Bool = true) -> CGFloat {
            BarFit.spacing(
                of: TopBar.items(place: .settings, reading: false, compact: true, alerts: alerts), room: room,
                measures: ControlSize.phone)
        }
        #expect(spacing(room: 370) == 8 && spacing(room: 356) == 8 && spacing(room: 343, alerts: false) == 8)
        #expect(abs(7 * 44 + 6 * spacing(room: 343) - 343) < 0.01)
        #expect(spacing(room: 100) == 0)
        #expect(BarFit.spacing(of: [.back], room: 10, measures: ControlSize.phone) == 8)
    }

    @Test func accountsKeepsTheInboxWordsAndAITheStateWords() throws {
        let sample = SampleData.bundled
        let inbox = try #require(sample.inboxes.first)
        var needsYou = inbox
        needsYou.status = .needsAttention
        #expect(InboxWords.status(needsYou) == "Needs you")
        // While its first sync runs, how far it has got, in core's words.
        var fetching = inbox
        fetching.status = .connecting
        #expect(InboxWords.status(fetching) == "Connecting…")
        fetching.firstSync = FirstSyncProgress(fetched: 120, total: 340)
        #expect(InboxWords.status(fetching) == "Fetching your mail · 120 of 340")
        fetching.status = .paused
        #expect(InboxWords.status(fetching) == "Paused")
        #expect(SettingsView.aiWords(sample.aiStatus).hasPrefix("Working."))
        var paused = sample.aiStatus
        paused.state = .paused
        paused.pending = 0
        #expect(SettingsView.aiWords(paused) == "AI is paused on your server, so there are no new summaries.")
    }

    /// The AI tab's Unsubscribing section: the browser agent's state in a word or two, the server's words under it
    /// (else a line of its own unless it works), and where a key is made.
    @Test func theBrowserAgentsStateWords() {
        var agent = BrowserAgentSettings(service: .browserUse, state: .working)
        #expect(BrowserAgentWords.short(agent) == "Working" && BrowserAgentWords.note(agent) == nil)
        agent.state = .keyRefused
        #expect(BrowserAgentWords.short(agent) == "Key refused")
        #expect(BrowserAgentWords.note(agent) == "Browser Use refused the key. Remove it and save a new one.")
        agent.state = .outOfCredit
        agent.detail = "Add credit at cloud.browser-use.com."
        #expect(BrowserAgentWords.short(agent) == "Out of credit")
        #expect(BrowserAgentWords.note(agent) == "Add credit at cloud.browser-use.com.")
        agent.state = .unavailable
        agent.detail = nil
        #expect(BrowserAgentWords.short(agent) == "Unavailable" && BrowserAgentWords.note(agent) != nil)
        #expect(BrowserAgentWords.keys.absoluteString == "https://cloud.browser-use.com")
        // Core's words on what Browser Use is sent are shown as they are.
        #expect(BrowserAgentDisclosure.title == "What Browser Use is sent" && BrowserAgentDisclosure.lines.count == 4)
    }
}
