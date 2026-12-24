import Foundation
import Testing
import UsualMailKit

@testable import UsualMailUI

/// Where a sender's page is among the window's places (`Navigation.sender`): over a stack or over search, from a mail
/// of theirs, and back to where that was.
@MainActor
struct SenderPlaceTests {
    private static let build = SenderKey(inboxId: "inb_northwind", address: "issue@weeklybuild.example")
    private static let ines = SenderKey(inboxId: "inb_northwind", address: "ines@lumen.example")

    private func opened(over nav: Navigation, _ key: SenderKey = build, name: String = "The Weekly Build") -> Navigation
    {
        var nav = nav
        nav.openSender(key, name: name)
        return nav
    }

    private func at(_ place: Place, reading: String? = nil) -> Navigation {
        Navigation(place: place, reading: reading)
    }

    // MARK: Over what shows

    @Test func itShowsOverAnyStackAndLeavesItAsItWas() {
        for place in [Place.tab(.reads), .screening, .toReply, .pinned, .snoozed, .inbox] {
            for reading in [nil, "thr_4"] {
                let before = at(place, reading: reading)
                var nav = opened(over: before)
                #expect(nav.place == .sender(Self.build) && nav.reading == nil && nav.stackPlace == place)
                #expect(nav.isCovered && !nav.showsTabs)
                #expect(nav.wide == before.wide, "as wide as what it is over")
                nav.back()
                #expect(nav == before)
            }
        }
    }

    @Test func overSearchItGoesBackToTheResultsOrTheMailReadFromThem() {
        for reading in [nil, "thr_4"] {
            var before = at(.pinned)
            before.openSearch()
            if let reading { before.open(reading) }
            var nav = opened(over: before)
            #expect(nav.place == .sender(Self.build) && nav.reading == nil && nav.wide)
            nav.back()
            #expect(nav == before)
        }
    }

    @Test func aMailReadFromItIsItsOwn() {
        var nav = opened(over: at(.tab(.reads), reading: "thr_4"))
        nav.open("thr_29")
        #expect(nav.reading == "thr_29" && nav.place == .sender(Self.build))
        nav.back()
        #expect(nav.reading == nil && nav.place == .sender(Self.build))
        nav.back()
        #expect(nav.reading == "thr_4" && nav.place == .tab(.reads))
        nav.back()
        #expect(nav == at(.tab(.reads)))
    }

    @Test func openedAgainFromAMailReadThereItIsAtItsList() {
        var nav = opened(over: at(.tab(.reads)))
        nav.open("thr_4")
        nav.openSender(Self.build, name: "The Weekly Build")
        #expect(nav.reading == nil && nav.place == .sender(Self.build))
        // Someone else's page takes its place: there is one at a time.
        nav.openSender(Self.ines, name: "Ines Carvalho")
        #expect(nav.place == .sender(Self.ines))
        nav.back()
        #expect(nav == at(.tab(.reads)))
    }

    // MARK: Leaving it

    @Test func goingAnywhereElseLeavesIt() {
        let over = opened(over: at(.tab(.home), reading: "thr_1"))
        for place in [Place.tab(.reads), .toReply, .settings, .inbox] {
            var nav = over
            nav.show(place)
            #expect(nav.sender == nil && nav.place == place)
        }
        var nav = over
        nav.openSettings(.blocked)
        #expect(nav.sender == nil && nav.place == .settings)
        // Its own stack again: as it was left.
        nav = over
        nav.show(.tab(.home))
        #expect(nav == at(.tab(.home), reading: "thr_1"))
    }

    @Test func searchAndTheSwitcherLeaveItToo() {
        var nav = opened(over: at(.tab(.home)))
        nav.openSearch()
        #expect(nav.place == .search && nav.sender == nil)
        nav = opened(over: nav)
        nav.choose(profile: "inb_harbor")
        #expect(nav.sender == nil && nav.place == .search && nav.activeProfile == "inb_harbor")
        nav = opened(over: at(.pinned))
        nav.choose(profile: nil)
        #expect(nav.place == .tab(.home), "the mail stack, from any other")
    }

    @Test func aCodesMailOpensOnIt() {
        // Over Settings, which holds no mail, the page does.
        var nav = opened(over: at(.settings))
        nav.openCode("thr_15")
        #expect(nav.place == .sender(Self.build) && nav.reading == "thr_15")
    }

    @Test func theAppCanOpenOnOne() {
        var nav = Navigation(place: .sender(Self.build), reading: "thr_4")
        #expect(nav.place == .sender(Self.build) && nav.reading == "thr_4" && nav.stackPlace == .tab(.home))
        nav.back()
        nav.back()
        #expect(nav == Navigation())
        #expect(Place.sender(Self.build).destination == nil)
    }

    // MARK: The capsule back

    @Test func theCapsuleNamesWhereItGoes() {
        var nav = opened(over: at(.tab(.receipts)))
        #expect(nav.returnTitle == "Receipts")
        nav.open("thr_4")
        #expect(nav.returnTitle == "The Weekly Build")
        // Over a mail left open, whose subject is no name: only "Back".
        #expect(opened(over: at(.pinned, reading: "thr_10")).returnTitle == nil)
        var search = at(.pinned)
        search.openSearch()
        #expect(opened(over: search).returnTitle == "Search")
        search.open("thr_1")
        #expect(opened(over: search).returnTitle == nil)
        // A long name, or one of two lines, leaves the row its buttons.
        var long = opened(over: at(.pinned), name: "The Fernhill Independent\nBooksellers Association")
        long.open("thr_4")
        #expect(long.returnTitle == "The Fernhill Independent Bo…")
    }

    @Test func theTopRowHasOnlyTheWayBackAndWithAMailItsButtons() {
        for compact in [false, true] {
            #expect(TopBar.items(place: .sender(Self.build), reading: false, compact: compact) == [.back, .gap])
            #expect(
                TopBar.items(place: .sender(Self.build), reading: true, compact: compact)
                    == [.back, .gap] + BarAction.mailActions.map(TopBar.Item.action))
        }
    }

    @Test func theIPhonesTabsGiveWayAndTheirSetStays() {
        var nav = Navigation()
        nav.press(.snoozed)
        var sets = TabSets(opening: nav)
        nav.open("thr_4")
        nav = opened(over: nav)
        sets.follow(nav)
        #expect(!TabSet.showsRow(nav) && TabSet.rowPlace(nav) == .snoozed)
        #expect(TabSet.holding(nav.place) == nil && sets.shown(on: nav) == .pages)
        nav.back()
        sets.follow(nav)
        #expect(TabSet.showsRow(nav) && sets.shown(on: nav) == .pages)
    }

    // MARK: Around it

    @Test func itSaysWhenTheInboxTheyWriteToStoppedSyncing() {
        var inboxes = SampleData.bundled.inboxes
        for index in inboxes.indices {
            inboxes[index].status = inboxes[index].id == "inb_personal" ? .needsAttention : .ok
        }
        let theirs = SenderKey(inboxId: "inb_personal", address: "updates@parcelway.example")
        var nav = opened(over: at(.pinned), theirs, name: "Parcelway")
        #expect(SyncWarning.shown(nav: nav, inboxes: inboxes).map(\.id) == ["inb_personal"])
        nav.open("thr_19")
        #expect(SyncWarning.shown(nav: nav, inboxes: inboxes).isEmpty)
        #expect(SyncWarning.shown(nav: opened(over: at(.pinned)), inboxes: inboxes).isEmpty, "another inbox's")
    }

    @Test func aLaunchOptionOpensIt() {
        func options(_ values: [String: String]) -> LaunchOptions { LaunchOptions { values[$0] } }
        let sender = "inb_northwind/issue@weeklybuild.example"
        let home = options(["UsualMailSender": sender]).navigation
        #expect(home.place == .sender(Self.build) && home.returnTitle == "Home" && home.reading == nil)
        let read = options(["UsualMailSender": sender, "UsualMailPlace": "reads", "UsualMailThread": "thr_4"])
        #expect(read.navigation.stackPlace == .tab(.reads))
        #expect(read.navigation.place == .sender(Self.build))
        for wrong in ["", "inb_northwind", "inb_northwind/", "/issue@weeklybuild.example"] {
            #expect(options(["UsualMailSender": wrong]).sender == nil, "\(wrong)")
        }
    }
}
