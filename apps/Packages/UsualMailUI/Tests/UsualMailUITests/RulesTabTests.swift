import AppKit
import SwiftUI
import Testing

@testable import UsualMailKit
@testable import UsualMailUI

/// Settings' Rules tab (`RulesTab`): the order its rules stand in, what it says of each, and in a window its switches
/// and a suggestion's answers.
@MainActor
@Suite(.serialized)
struct RulesTabTests {
    private func rule(_ id: String, _ source: RuleSource, enabled: Bool = true) -> Rule {
        Rule(
            id: id, inboxId: "inb_northwind", text: id, match: RuleMatch(from: "\(id)@bulk.example"), then: [.done],
            source: source, enabled: enabled, createdBy: .person(deviceId: "dev_1"),
            createdAt: SampleData.bundled.now)
    }

    /// The server's order (docs/contract.md, "Rules and learning"), with what still waits for an answer before it.
    @Test func suggestionsComeFirstThenTheOrderTheyAreCheckedIn() {
        let oldestFirst = [
            rule("a", .agent), rule("b", .person), rule("c", .agent, enabled: false), rule("d", .correction),
            rule("e", .person, enabled: false), rule("f", .agent), rule("g", .agent, enabled: false),
        ]
        let shown = RulesInOrder(oldestFirst)
        #expect(shown.suggested.map(\.id) == ["g", "c"])
        #expect(shown.kept.map(\.id) == ["e", "d", "b", "f", "a"])
        #expect(!shown.isEmpty && RulesInOrder([]).isEmpty)
        #expect(
            !RulesInOrder([rule("c", .agent, enabled: false)]).isEmpty && !RulesInOrder([rule("b", .person)]).isEmpty)
    }

    @Test func eachSaysWhoMadeItAndHowMuchItSorted() throws {
        let sample = Dictionary(uniqueKeysWithValues: SampleData.bundled.rules.map { ($0.id, $0) })
        #expect(try RulesTabWords.note(#require(sample["rul_1"])) == "You made it · Used 14 times")
        #expect(try RulesTabWords.note(#require(sample["rul_2"])) == "You taught it by correcting · Used 6 times")
        var suggestion = try #require(sample["rul_4"])
        #expect(RulesTabWords.note(suggestion) == "Claude Code suggested it · Not used yet")
        suggestion.hits = 1
        suggestion.createdBy = .agent(agentId: "dev_agent_1", name: "")
        #expect(RulesTabWords.note(suggestion) == "An agent suggested it · Used once")
        // One from before rules recorded their maker.
        suggestion.createdBy = .system
        #expect(RulesTabWords.maker(suggestion) == "An agent suggested it")
        #expect(RulesTabWords.none(makes: true).contains("menu can make a rule"))
        #expect(!RulesTabWords.none(makes: false).contains("menu"))
    }

    @Test func howTheyWorkIsSaidOnceUnderTheLastInbox() {
        let inboxes = SampleData.bundled.inboxes
        #expect(inboxes.map { RulesTabWords.footer(under: $0, of: inboxes) } == [[], [], RulesTabWords.how])
        #expect(RulesTabWords.footer(under: inboxes[0], of: [inboxes[0]]) == RulesTabWords.how)
    }

    // MARK: In a window

    private func open(_ store: MailStore, inbox: String? = nil) async throws -> ClickedWindow {
        #expect(Theme.registerFonts().isEmpty)
        let window = ClickedWindow(
            RulesTab(inboxId: inbox).environment(store).environment(\.windowSize, CGSize(width: 1512, height: 982)),
            width: 700, height: 900)
        try await Task.sleep(for: .milliseconds(400))
        return window
    }

    /// From the top down.
    private func switches(in window: ClickedWindow) -> [NSSwitch] { window.views(NSSwitch.self) }

    private func enabled(_ id: String, in store: MailStore) -> Bool? {
        store.lists.inboxes.flatMap { store.lists.rules(inbox: $0.id) }.first { $0.id == id }?.enabled
    }

    @Test func aProfileShowsOnlyItsOwn() async throws {
        let store = try await heldStore()
        let all = try await open(store)
        // A suggestion has two answers instead of a switch.
        #expect(switches(in: all).count == 3)
        all.close()
        for (inbox, count) in [("inb_northwind", 2), ("inb_harbor", 1), ("inb_personal", 0)] {
            let window = try await open(store, inbox: inbox)
            #expect(switches(in: window).count == count, "\(inbox)")
            window.close()
        }
    }

    @Test func anInboxThatHasLearnedNothingSaysSo() async throws {
        let inbox = SampleData.bundled.inboxes[0]
        var data = SampleData.bundled
        data.rules = []
        let window = try await open(try await RuleServer().store(data), inbox: inbox.id)
        defer { window.close() }
        /// What its page would be as tall as, with and without the words, and how rules work under them.
        func page(_ words: String?) -> CGFloat {
            let window = ClickedWindow(
                SettingsView.page(.rules) {
                    SettingsView.group(inbox.name, footer: RulesTabWords.how) {
                        if let words { SettingsView.words(words) }
                    }
                }, width: 700, height: 900)
            defer { window.close() }
            return window.scrolledHeight
        }
        let said = page(RulesTabWords.none(makes: true))
        #expect(window.scrolledHeight == said && said > page(nil) + 10)
    }

    @Test func aSwitchTurnsItsRuleOffAndOn() async throws {
        let server = RuleServer()
        let store = try await server.store()
        let window = try await open(store, inbox: "inb_northwind")
        defer { window.close() }
        let first = try #require(switches(in: window).first)
        #expect(first.state == .on)
        first.performClick(nil)
        try await waitUntil("it is off") { self.enabled("rul_2", in: store) == false }
        #expect(server.changes == [.init(route: "PATCH /v1/rules/rul_2", body: .object(["enabled": .bool(false)]))])
        try await waitUntil("its switch is too") { first.state == .off }
        first.performClick(nil)
        try await waitUntil("it is on again") { self.enabled("rul_2", in: store) == true }
        #expect(server.changes.last?.body == .object(["enabled": .bool(true)]))
    }

    @Test func aSwitchStaysWhereItWasPutWhileTheServerIsAsked() async throws {
        let server = RuleServer()
        server.hold(true)
        let store = try await server.store()
        let window = try await open(store, inbox: "inb_northwind")
        defer { window.close() }
        let first = try #require(switches(in: window).first)
        first.performClick(nil)
        try await waitUntil("the server is asked") { !server.routes.isEmpty }
        try await Task.sleep(for: .milliseconds(300))
        #expect(first.state == .off && enabled("rul_2", in: store) == true)
        server.hold(false)
        try await waitUntil("it is off") { self.enabled("rul_2", in: store) == false }
        #expect(first.state == .off)
    }

    /// A row alone, 600 points wide: its words at the top, a suggestion's answers at the foot.
    private func row(_ id: String, _ store: MailStore, open: @escaping () -> Void = {}) async throws -> ClickedWindow {
        #expect(Theme.registerFonts().isEmpty)
        let rule = try #require(SampleData.bundled.rules.first { $0.id == id })
        let row = RuleRow(rule: rule, open: open).environment(store).frame(width: 600)
        let window = ClickedWindow(row, width: 600, height: NSHostingView(rootView: row).fittingSize.height)
        try await Task.sleep(for: .milliseconds(100))
        return window
    }

    @Test func aSuggestionIsTurnedOnByItsFirstAnswer() async throws {
        let server = RuleServer()
        let store = try await server.store()
        var opened = 0
        let window = try await row("rul_4", store) { opened += 1 }
        defer { window.close() }
        try window.click(40, window.host.bounds.height - 14)
        try await waitUntil("it is used") { self.enabled("rul_4", in: store) == true }
        #expect(server.changes == [.init(route: "PATCH /v1/rules/rul_4", body: .object(["enabled": .bool(true)]))])
        #expect(opened == 0)
    }

    @Test func pressingItsWordsOpensIt() async throws {
        let server = RuleServer()
        let store = try await server.store()
        for id in ["rul_1", "rul_4"] {
            var opened = 0
            let window = try await row(id, store) { opened += 1 }
            defer { window.close() }
            try window.click(40, 14)
            try await waitUntil("it opens") { opened == 1 }
        }
        #expect(server.routes.isEmpty)
    }

    /// Shows the sheet on the screen for a moment (a sheet can't be kept off it, known-issues.md), so it runs only with
    /// `USUAL_MAIL_ONSCREEN_TESTS=1` (apps-tests.md).
    @Test(.enabled(if: ProcessInfo.processInfo.environment["USUAL_MAIL_ONSCREEN_TESTS"] == "1"))
    func aRuleOpensToChange() async throws {
        let window = try await open(try await RuleServer().store(), inbox: "inb_northwind")
        defer { window.close() }
        let first = try #require(switches(in: window).first)
        try window.click(80, window.frame(of: first).midY)
        try await waitUntil("its sheet is there") { window.host.window?.attachedSheet != nil }
        let sheet = try #require(window.host.window?.attachedSheet)
        window.host.window?.endSheet(sheet)
    }

    @Test func aRefusalIsSaidInItsRowAndTheSwitchGoesBack() async throws {
        let server = RuleServer()
        server.refuse("Too many rules are on")
        let store = try await server.store()
        let window = try await open(store, inbox: "inb_northwind")
        defer { window.close() }
        let first = try #require(switches(in: window).first)
        let second = try #require(switches(in: window).last)
        func top(_ view: NSView) -> CGFloat { view.convert(view.bounds, to: window.host).minY }
        let before = top(second) - top(first)
        first.performClick(nil)
        try await waitUntil("the server was asked") { !server.routes.isEmpty }
        // The words push the next rule down.
        try await waitUntil("it is said") { top(second) - top(first) > before + 8 }
        try await waitUntil("the switch is back") { first.state == .on }
        #expect(enabled("rul_2", in: store) == true)
    }
}
