import AppKit
import SwiftUI
import Testing

@testable import UsualMailKit
@testable import UsualMailUI

/// The sheet for a rule (`RuleSheet`): what it says, and in a window what its keys do.
@MainActor
@Suite(.serialized)
struct RuleSheetTests {
    /// A new rule for The Weekly Build, opened from its mail.
    private func form(_ store: MailStore, mail id: String = "thr_4") async throws -> RuleForm {
        let mail = try #require(await store.currentThread(id: id))
        return RuleAsk.new(try #require(SenderLink(mail)), mail: mail).form(in: store)
    }

    private func rule(_ id: String) throws -> Rule { try #require(SampleData.bundled.rules.first { $0.id == id }) }

    // MARK: What it says

    @Test func itsTitleSaysWhatItIs() throws {
        #expect(RuleSheetWords.title(nil) == "New rule")
        #expect(RuleSheetWords.title(try rule("rul_1")) == "Change rule")
        var suggestion = try rule("rul_4")
        #expect(RuleSheetWords.title(suggestion) == "Suggested by Claude Code")
        suggestion.createdBy = .agent(agentId: "dev_agent_1", name: "")
        #expect(RuleSheetWords.title(suggestion) == "Suggested rule")
        // Turned on, it is a rule like the others.
        suggestion.enabled = true
        #expect(RuleSheetWords.title(suggestion) == "Change rule")
    }

    @Test func whoseMailItIsFor() {
        func who(_ match: RuleMatch, _ name: String?) -> [String?] {
            let words = RuleSheetWords.who(match, name: name)
            return [words.title, words.detail]
        }
        let from = RuleMatch(from: "issue@weeklybuild.example")
        #expect(who(from, "The Weekly Build") == ["The Weekly Build", "issue@weeklybuild.example"])
        #expect(who(from, "The Weekly\nBuild ") == ["The Weekly Build", "issue@weeklybuild.example"])
        // Without a name, or with the address for one, the address alone.
        #expect(who(from, nil) == ["issue@weeklybuild.example", nil] && who(from, " ") == who(from, nil))
        #expect(who(from, "Issue@WeeklyBuild.example") == who(from, nil))
        #expect(
            who(RuleMatch(domain: "weeklybuild.example"), "The Weekly Build")
                == ["Everyone at weeklybuild.example", nil])
        #expect(
            who(RuleMatch(listId: "weekly-build.weeklybuild.example"), "The Weekly Build")
                == ["The mailing list", "weekly-build.weeklybuild.example"])
        // One made elsewhere can go by more than one of them.
        let both = RuleMatch(from: "issue@weeklybuild.example", automated: true)
        #expect(who(both, nil) == [RuleWords.whose(both, name: nil), nil])
        #expect(who(RuleMatch(automated: true), nil).first == RuleWords.whose(RuleMatch(automated: true), name: nil))
        #expect([0, 1, 91].map(RuleSheetWords.count) == ["none here", "1 mail", "91 mails"])
    }

    @Test func itsNewestMailsAreCalledByTheirSubjects() throws {
        var mail = try #require(SampleData.bundled.threads.first { $0.id == "thr_4" })
        mail.subject = "Issue\n 42 "
        #expect(RuleSheetWords.line(mail) == "Issue 42")
        mail.subject = " "
        #expect(RuleSheetWords.line(mail) == "(no subject)")
    }

    @Test func whatCanHappenToIt() {
        #expect(
            RuleSheetWords.categories(with: nil).map(RuleSheetWords.category)
                == ["As usual", "Conversation", "Newsletter", "Receipt", "Invoice", "Update"])
        #expect(RuleSheetWords.categories(with: .receipt) == RuleSheetWords.categories(with: nil))
        // A rule's own that nobody chooses by hand can stay.
        #expect(RuleSheetWords.categories(with: .otp).last == .otp)
        #expect(RuleSheetWords.categories(with: .otp).count == RuleSheetWords.categories(with: nil).count + 1)
        #expect(
            RuleForm.Place.allCases.map(RuleSheetWords.place) == ["As usual", "Archive", "To reply", "Pinned", "Trash"])
        #expect(RuleForm.TaskChoice.allCases.map(RuleSheetWords.task) == ["As usual", "Always", "Never"])
    }

    @Test func whenItSortsAndWhatItLeavesAlone() async throws {
        let store = try await heldStore()
        let form = try await form(store)
        #expect(RuleSheetWords.when(form) == "This mail is sorted at once, and new mail as it comes.")
        #expect(RuleSheetWords.when(RuleForm(changing: try rule("rul_1"))) == "New mail is sorted as it comes.")
        // Nor is its own mail sorted by a rule for words its subject lacks.
        form.subject = "invoice"
        #expect(RuleSheetWords.when(form) == "New mail is sorted as it comes.")
        form.subject = ""
        var off = try rule("rul_1")
        off.enabled = false
        #expect(RuleSheetWords.when(RuleForm(changing: off)).contains("off"))
        #expect(RuleSheetWords.present(91, place: .archive) == "Also sort the 91 mails already here")
        #expect(RuleSheetWords.present(1, place: .asUsual) == "Also sort the mail already here")
        #expect(RuleSheetWords.present(2, place: .trash) == "Also move the 2 mails already here to Trash")
        // It brings nothing back from the archive, which only what would has to say.
        func saysArchived() -> Bool { RuleSheetWords.left(form).contains("Archived mail stays there") }
        for place in RuleForm.Place.allCases {
            form.place = place
            #expect(saysArchived() == (place == .toReply || place == .pinned), "\(place)")
            #expect(
                RuleSheetWords.left(form).hasSuffix("sorted by hand stays. Undo takes it all back.") != saysArchived())
        }
        (form.place, form.task) = (.asUsual, .always)
        #expect(saysArchived())
        // Archived or thrown away, it is no task.
        form.place = .archive
        #expect(!saysArchived())
    }

    @Test func itsButtonsSayWhatTheyDo() async throws {
        let store = try await heldStore()
        let form = try await form(store)
        #expect(RuleSheetWords.save(form) == "Save" && RuleSheetWords.saving(form) == "Saving…")
        form.sortsPresent = true
        #expect(RuleSheetWords.saving(form) == "Sorting…")
        let (own, suggestion) = (try rule("rul_1"), try rule("rul_4"))
        #expect(RuleSheetWords.save(RuleForm(changing: suggestion)) == "Use this rule")
        #expect(RuleSheetWords.save(RuleForm(changing: own)) == "Save")
        #expect(
            RuleSheetWords.remove(own) == "Remove rule" && RuleSheetWords.remove(suggestion) == "Dismiss suggestion")
        // Nothing takes either back, which is said first.
        for rule in [own, suggestion] { #expect(RuleSheetWords.question(rule).words.contains("gone for good")) }
        #expect(RuleSheetWords.question(own).button == "Remove")
        #expect(RuleSheetWords.question(suggestion).button == "Dismiss")
    }

    @Test func whichRuleItTakesThePlaceOf() async throws {
        let form = try await form(try await heldStore())
        let other = try rule("rul_2")
        form.category = .notification
        #expect(RuleSheetWords.replaces(other, by: form) == "Takes the place of “The Weekly Build is a newsletter”.")
        // One that does just the same, as the sheet opens with.
        form.category = .newsletter
        #expect(RuleSheetWords.replaces(other, by: form) == "You already have this rule.")
    }

    // MARK: In a window

    private static let window = CGSize(width: 1512, height: 982)

    private func open(
        _ form: RuleForm, _ store: MailStore, window size: CGSize = window,
        done: @escaping (RuleForm?) -> Void = { _ in }
    ) -> ClickedWindow {
        let sheet = RuleSheet(form, done: done).environment(store).environment(\.windowSize, size)
        // Read and clicked where things end up.
        return ClickedWindow(sheet.unanimated(), width: 420, height: 800)
    }

    /// Open, with what the server said of its mail there and at rest.
    private func settled(_ form: RuleForm, _ store: MailStore) async throws -> ClickedWindow {
        let window = open(form, store)
        try await waitUntil("each choice is counted") {
            form.choices.count > 1 && form.choices.allSatisfy { form.count(of: $0) != nil }
        }
        try await pause(.milliseconds(700))
        return window
    }

    @Test func itLooksWhoElseItCanBeForAndCountsAgainForTheSubjectsWords() async throws {
        let store = try await RuleServer(fits: 3).store()
        let form = try await form(store)
        let window = open(form, store)
        defer { window.close() }
        try await waitUntil("the domain and the list are there") { form.choices.count == 3 }
        form.subject = "issue"
        #expect(form.count(of: form.whose) == nil)
        try await waitUntil("the mail with that word is counted") { form.count(of: form.whose) == 3 }
    }

    @Test func aPressChoosesWhoseMailItIsFor() async throws {
        let store = try await RuleServer(fits: 3).store()
        let form = try await form(store)
        let window = try await settled(form, store)
        defer { window.close() }
        // The mailing list stands right over the subject's words.
        let subject = try #require(window.views(NSTextField.self).first)
        #expect(form.choices.count == 3 && form.whose == form.choices[0])
        try window.click(120, window.frame(of: subject).minY - 30)
        try await waitUntil("the list is chosen") { form.whose == form.choices[2] }
    }

    @Test func tasksAreAskedAboutOnlyWhereTheyAreAndForMailThatStays() async throws {
        /// How far under the subject's words the last of what happens to the mail stands.
        func rows(tasks: Bool = true, _ place: RuleForm.Place) async throws -> CGFloat {
            var data = SampleData.bundled
            if !tasks { data.counts.all.tasks = nil }
            let store = try await RuleServer().store(data, tasks: tasks)
            let form = try await form(store)
            form.place = place
            let window = try await settled(form, store)
            defer { window.close() }
            let subject = try #require(window.views(NSTextField.self).first)
            let read = try #require(window.views(NSSwitch.self).first)
            return window.frame(of: read).minY - window.frame(of: subject).minY
        }
        let all = try await rows(.pinned)
        let archived = try await rows(.archive)
        let older = try await rows(tasks: false, .pinned)
        #expect(all > archived + 20 && abs(archived - older) < 1, "\(all) \(archived) \(older)")
    }

    /// The newest of it is listed among what scrolls; the switch to sort it stands over the buttons.
    @Test func theMailAlreadyHereIsListedAndCanBeSortedToo() async throws {
        func heights(fits: Int, sorts: Bool = false) async throws -> (scrolled: CGFloat, foot: CGFloat) {
            let store = try await RuleServer(fits: fits).store()
            let form = try await form(store)
            (form.place, form.sortsPresent) = (.archive, sorts)
            let window = try await settled(form, store)
            defer { window.close() }
            return (window.scrolledHeight, window.height - window.scrolledHeight)
        }
        let none = try await heights(fits: 0)
        let some = try await heights(fits: 91)
        #expect(some.scrolled > none.scrolled + 40 && some.foot > none.foot + 20, "\(none) \(some)")
        // Then it says what is left alone.
        let sorted = try await heights(fits: 91, sorts: true)
        #expect(sorted.scrolled == some.scrolled && sorted.foot > some.foot + 10, "\(some) \(sorted)")
    }

    @Test func theRuleWhosePlaceItTakesIsNamedOverTheButtons() async throws {
        func foot(_ rules: [Rule]) async throws -> CGFloat {
            var data = SampleData.bundled
            data.rules = rules
            let store = try await RuleServer().store(data)
            let form = try await form(store)
            (form.category, form.place) = (.notification, .archive)
            let window = try await settled(form, store)
            defer { window.close() }
            return window.height - window.scrolledHeight
        }
        var own = try rule("rul_2")
        own.match = RuleMatch(from: "issue@weeklybuild.example")
        let (alone, taking) = (try await foot([]), try await foot([own]))
        #expect(taking > alone + 10, "\(alone) \(taking)")
    }

    @Test func onlyARuleThatIsThereCanBeRemoved() async throws {
        let store = try await RuleServer().store()
        let mail = try #require(await store.currentThread(id: "thr_4"))
        var made = try rule("rul_2")
        made.match = RuleMatch(from: "issue@weeklybuild.example")
        func scrolled(_ ask: RuleAsk) async throws -> CGFloat {
            let window = try await settled(ask.form(in: store), store)
            defer { window.close() }
            return window.scrolledHeight
        }
        let new = try await scrolled(.new(try #require(SenderLink(mail)), mail: nil))
        let changed = try await scrolled(.change(made, mail: nil))
        #expect(changed > new + 30, "\(new) \(changed)")
    }

    /// Shows the question on the screen for about a second each time (a sheet can't be kept off it, known-issues.md),
    /// so it runs only with `USUAL_MAIL_ONSCREEN_TESTS=1` (apps-tests.md).
    @Test(.enabled(if: ProcessInfo.processInfo.environment["USUAL_MAIL_ONSCREEN_TESTS"] == "1"))
    func removingItAsksFirstAndClosesOnceItIsGone() async throws {
        let active = try ActiveApp()
        defer { active.end() }
        let server = RuleServer()
        server.refuse("Not now.")
        let store = try await server.store()
        let form = RuleForm(changing: try rule("rul_3"))
        var done: [RuleForm?] = []
        let window = open(form, store) { done.append($0) }
        defer { window.close() }
        try await Task.sleep(for: .milliseconds(900))
        func remove() async throws {
            // The last row of what scrolls.
            let scroll = try #require(window.views(NSScrollView.self).first)
            try window.click(80, window.frame(of: scroll).minY + window.scrolledHeight - 42)
            var button: NSButton?
            try await waitUntil("it asks") {
                @MainActor func buttons(in view: NSView) -> [NSButton] {
                    if let button = view as? NSButton { return [button] }
                    return view.subviews.flatMap { buttons(in: $0) }
                }
                button = NSApp.windows.filter { $0 !== window.host.window }.compactMap(\.contentView)
                    .flatMap(buttons).first { $0.title == "Remove" }
                return button != nil
            }
            button?.performClick(nil)
        }
        try await remove()
        try await waitUntil("it says why not") { form.refusal == "Not now." }
        try await Task.sleep(for: .milliseconds(900))
        #expect(done.isEmpty)
        server.refuse(nil)
        try await remove()
        try await waitUntil("it closes") { !done.isEmpty }
        #expect(done.count == 1 && done[0] == nil && form.refusal == nil)
        #expect(server.routes == ["DELETE /v1/rules/rul_3", "DELETE /v1/rules/rul_3"])
    }

    @Test func returnKeepsItAndSortsTheMailHere() async throws {
        let server = RuleServer(fits: 91)
        let store = try await server.store()
        let form = try await form(store)
        (form.category, form.place) = (.notification, .archive)
        var done: [RuleForm?] = []
        let window = open(form, store) { done.append($0) }
        defer { window.close() }
        try await waitUntil("the mail here is counted") { form.present != nil }
        form.sortsPresent = true
        try await Task.sleep(for: .milliseconds(200))
        try window.press(.enter)
        try await waitUntil("it is kept") { !done.isEmpty }
        #expect(done.count == 1 && done[0] === form)
        #expect(server.routes == ["POST /v1/inboxes/inb_northwind/rules", "POST /v1/rules/rul_new/apply"])
        #expect(server.changes.last?.body == .object(["threadIds": .array([.string("thr_4")]), "all": .bool(true)]))
        #expect(store.lastAction.map { ActionWords.done($0) } == "Rule made, and 91 mails sorted.")
    }

    @Test func withNothingChosenReturnDoesNothing() async throws {
        let server = RuleServer(fits: 3)
        let store = try await server.store()
        var done = 0
        let form = try await form(store)
        let window = open(form, store) { _ in done += 1 }
        defer { window.close() }
        try await waitUntil("the mail here is counted") { form.present != nil }
        try await Task.sleep(for: .milliseconds(200))
        // Its button is off, not only without an effect.
        #expect(try !window.press(.enter))
        try await Task.sleep(for: .milliseconds(200))
        #expect(done == 0 && server.routes.isEmpty && !form.isSaving)
    }

    @Test func escLeavesEverythingAsItWas() async throws {
        let server = RuleServer(fits: 3)
        let store = try await server.store()
        var done: [RuleForm?] = []
        let form = try await form(store)
        form.place = .archive
        let window = open(form, store) { done.append($0) }
        defer { window.close() }
        try await Task.sleep(for: .milliseconds(200))
        try window.press(.escape)
        try await waitUntil("it is left") { !done.isEmpty }
        #expect(done.count == 1 && done[0] == nil && server.routes.isEmpty)
    }

    @Test func aRefusalIsSaidAndItStaysOpen() async throws {
        let server = RuleServer()
        server.refuse("A rule needs something to match")
        let store = try await server.store()
        var done = 0
        let form = try await form(store)
        form.place = .archive
        let window = open(form, store) { _ in done += 1 }
        defer { window.close() }
        try await Task.sleep(for: .milliseconds(500))
        let height = window.height
        try window.press(.enter)
        try await waitUntil("it was refused") { form.refusal != nil }
        #expect(form.refusal == "A rule needs something to match" && done == 0)
        try await waitUntil("the words are there") { window.height > height }
    }

    /// The switch for the mail already here stands over the buttons, not among what scrolls.
    @Test func itIsAsTallAsWhatItHoldsUntilTheWindowIsShorter() async throws {
        let server = RuleServer(fits: 91)
        let store = try await server.store()
        func height(in size: CGSize) async throws -> CGFloat {
            let form = try await form(store)
            form.place = .archive
            let window = open(form, store, window: size)
            defer { window.close() }
            try await waitUntil("the mail here is counted") { form.present != nil }
            try await Task.sleep(for: .milliseconds(700))
            #expect(window.host.fittingSize.width == 420)
            return window.height
        }
        let whole = try await height(in: Self.window)
        let small = CGSize(width: 820, height: 560)
        let cut = try await height(in: small)
        #expect(try whole > cut && cut <= #require(AddMailboxSheet.maxHeight(window: small)))
        #expect(try whole < #require(AddMailboxSheet.maxHeight(window: Self.window)))
    }
}

extension ClickedWindow {
    enum Key {
        case enter, escape
    }

    /// The key as the window's default and cancel buttons take it. Returns whether one did.
    @discardableResult
    func press(_ key: Key) throws -> Bool {
        let (character, code): (String, UInt16) = key == .enter ? ("\r", 36) : ("\u{1b}", 53)
        let window = try #require(host.window)
        let event = try #require(
            NSEvent.keyEvent(
                with: .keyDown, location: .zero, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                windowNumber: window.windowNumber, context: nil, characters: character,
                charactersIgnoringModifiers: character, isARepeat: false, keyCode: code))
        return window.performKeyEquivalent(with: event)
    }

    fileprivate var height: CGFloat {
        host.layoutSubtreeIfNeeded()
        return host.fittingSize.height
    }
}
