import CoreGraphics
import Testing
import UsualMailKit

@testable import UsualMailUI

/// The switch's plus: last in the pill, drawn as the profiles are, saying what it does until its sheet opens, and
/// opening the shared steps for a new inbox (Sign in with Google, and IMAP where the server takes it). And how many
/// profiles fit with it, and the circle for every inbox picked.
@MainActor
struct RailPlusTests {
    @Test func itIsAHugeiconsPlusInTheCatalog() {
        #expect(Icon.add.rawValue == "plus-sign")
        #expect(Icon.bundle.image(forResource: Icon.add.rawValue) != nil)
    }

    @Test func itsTooltipSaysWhatItDoesUntilItsSheetOpens() {
        let help = AddMailboxButton.help(nil)
        #expect(AddMailboxButton.tooltip(help, isOpen: false) == "Add a Gmail account")
        #expect(AddMailboxButton.tooltip(help, isOpen: true) == nil)
        // The open rail names it beside its icon instead.
        #expect(AddMailboxButton.tooltip(help, isOpen: false, railOpen: true) == nil)
    }

    @Test func itAddsAMailboxWhereTheServerTakesIMAPAndGmailWhereItDoesnt() {
        func info(_ providers: [ProviderKind]?) -> ServerInfo {
            ServerInfo(name: "usual-mail", version: "0.2.0", apiVersion: 1, providers: providers)
        }
        // Not heard from the server yet, or a server on Cloudflare: Gmail alone, as before.
        #expect(AddMailboxSheet.title(nil) == "Add a Gmail account")
        #expect(AddMailboxSheet.title(info([.gmail])) == "Add a Gmail account")
        // Node, and a server before 0.2.0, which sends no list and takes both.
        #expect(AddMailboxSheet.title(info([.imap, .gmail])) == "Add a mailbox")
        #expect(AddMailboxSheet.title(info(nil)) == "Add a mailbox")
        #expect(AddMailboxButton.help(info(nil)) == "Add a mailbox")
        #expect(MailboxChoice.offered(nil) == [.gmail])
        #expect(MailboxChoice.offered(info([.gmail])) == [.gmail])
        #expect(MailboxChoice.offered(info([.gmail, .imap])) == [.gmail, .imap])
        #expect(MailboxChoice.offered(info(nil)) == [.gmail, .imap])
        #expect(MailboxChoice.offered(info([.gmail, .unknown("exchange")])) == [.gmail])
        #expect(MailboxChoice.title(.gmail) == "Gmail" && MailboxChoice.title(.imap) == "Another mailbox (IMAP)")
    }

    @Test func itOffersOutlookWhereTheServerSignsInWithMicrosoft() {
        func info(_ providers: [ProviderKind]?, microsoft: Bool?) -> ServerInfo {
            ServerInfo(
                name: "usual-mail", version: "0.4.0", apiVersion: 1, providers: providers,
                microsoftSignIn: microsoft.map(MicrosoftSignInInfo.init(available:)))
        }
        // With or without an app registration: the step helps to make one.
        #expect(MailboxChoice.offered(info([.gmail, .imap, .outlook], microsoft: false)) == [.gmail, .outlook, .imap])
        #expect(MailboxChoice.offered(info([.gmail, .imap, .outlook], microsoft: true)) == [.gmail, .outlook, .imap])
        // On Cloudflare, without IMAP: a mailbox to choose all the same.
        let cloudflare = info([.gmail, .outlook], microsoft: true)
        #expect(MailboxChoice.offered(cloudflare) == [.gmail, .outlook])
        #expect(AddMailboxSheet.title(cloudflare) == "Add a mailbox")
        // Its sheet on the iPhone: all of the screen for a choice and its form, half of it first for Gmail alone.
        #expect(AddMailboxSheet.detents(cloudflare) == [.large])
        #expect(AddMailboxSheet.detents(info([.gmail], microsoft: nil)) == [.medium, .large])
        // A server before 0.4.0 says nothing of Microsoft.
        #expect(MailboxChoice.offered(info(nil, microsoft: nil)) == [.gmail, .imap])
        #expect(MailboxChoice.title(.outlook) == "Outlook or Microsoft 365")
        #expect([MailboxKind.gmail, .outlook, .imap].map(\.provider) == [.gmail, .outlook, .imap])
    }

    @Test func thePickedCircleForEveryInboxHasADot() {
        // Hugeicons' free set: the plain small circle, and its RadioButtonIcon, a circle with a dot.
        #expect(Rail.allInboxesIcon(picked: false) == .allInboxes)
        #expect(Rail.allInboxesIcon(picked: true) == .allInboxesChosen)
        #expect(Icon.allInboxes.rawValue == "circle-small")
        #expect(Icon.allInboxesChosen.rawValue == "radio-button")
        #expect(Icon.bundle.image(forResource: Icon.allInboxesChosen.rawValue) != nil)
        // Drawn from this package's catalog in its own colours, so it takes the wallpaper's tone as the others do.
        #expect(Icon.allInboxesChosen.designed == nil && Icon.allInboxesChosen.catalog == Icon.bundle)
    }

    @Test func itOpensTheSharedStepForANewInboxAtOnceWhereGmailIsAllItOffers() {
        // The same step as Settings' "Add a Gmail account…": no inbox to reconnect, Google's page opened as soon as it
        // can.
        let step = AddMailboxSheet.step(alone: true)
        #expect(step.inboxId == nil)
        #expect(step.startsAtOnce)
        #expect(step.title == "Sign in with Google")
        // Where another mailbox is offered too, Google's page waits for its button: the person may have come for IMAP.
        #expect(!AddMailboxSheet.step(alone: false).startsAtOnce)
    }

    @Test func aNewInboxShowsTheIconTheServerGaveIt() {
        #expect(Icon(InboxIcon.briefcase) == .briefcase)
        // One the app doesn't know yet shows the switch's circle.
        #expect(Icon(InboxIcon.unknown("anchor")) == .allInboxes)
    }

    @Test func threeInboxesFitTheSmallestWindowAboveSettings() {
        // The circle for every inbox and the plus, in the pill; the rail's seven buttons (search, To reply, Pinned,
        // Snoozed, Drafts, the classic inbox, settings) and the least room above settings.
        #expect(RailFit.buttons == Rail.lists.count + 3)
        #expect(RailFit.pill(inboxes: 0) == 68)
        #expect(RailFit.height(inboxes: 0) == 362)
        #expect(RailFit.pill(inboxes: 1) - RailFit.pill(inboxes: 0) == 28)

        // Settings sits as far above the window's bottom edge as the rail's top is below its top edge.
        let top = MailLayout(size: CGSize(width: 820, height: 560)).top
        #expect(top == 56)
        #expect(top + RailFit.column(windowHeight: 560) + top == 560)
        #expect(RailFit.column(windowHeight: 560) == 448)

        #expect(RailFit.height(inboxes: 3) <= RailFit.column(windowHeight: 560))
        #expect(RailFit.height(inboxes: 4) > RailFit.column(windowHeight: 560))
        #expect(RailFit.inboxesThatFit(windowHeight: 560) == 3)
        #expect(RailFit.inboxesThatFit(windowHeight: 982) == 15)
        #expect(RailFit.inboxesThatFit(windowHeight: 100) == 0)
    }

    @Test func moreInboxesThanFitScrollBetweenTheCircleAndThePlus() {
        // Every one shows while they fit.
        #expect(RailFit.scrollHeight(inboxes: 0, windowHeight: 560) == nil)
        #expect(RailFit.scrollHeight(inboxes: 3, windowHeight: 560) == nil)
        #expect(RailFit.scrollHeight(inboxes: 15, windowHeight: 982) == nil)
        // One more, and they scroll in the room of three, so the pill is as tall as with three and settings stays clear.
        for count in [4, 12, 40] {
            let scrolling = RailFit.scrollHeight(inboxes: count, windowHeight: 560)
            #expect(scrolling == RailFit.rows(3))
            let pill = 2 * RailFit.pillPadding + 2 * RailFit.row + 2 * RailFit.rowSpacing + (scrolling ?? 0)
            #expect(pill == RailFit.pill(inboxes: 3))
        }
        #expect(RailFit.scrollHeight(inboxes: 16, windowHeight: 982) == RailFit.rows(15))
    }
}
