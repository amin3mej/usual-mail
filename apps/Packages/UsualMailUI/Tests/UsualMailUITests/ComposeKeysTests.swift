import AppKit
import SwiftUI
import Testing

@testable import UsualMailKit
@testable import UsualMailUI

/// The composer's keys in a window: Return and Tab after a name or an address, ⌘Return in a reply session, and the
/// question before a mail goes out unfinished.
@MainActor
@Suite(.serialized)
struct ComposeKeysTests {
    private let anna = Person(email: "anna.boss@bigclient.example", name: "Anna Boss", lastAt: SampleData.bundled.now)
    private let annika = Person(email: "annika@home.example", name: "Annika Berg", lastAt: SampleData.bundled.now)

    /// A new mail in a window, the keyboard in its To line, `begun` typed and these people found for it.
    private func toLine(_ begun: String, found people: [Person]) async throws -> (ComposeModel, ClickedWindow) {
        let store = try await heldStore()
        let model = ComposeModel(.new(inboxId: "inb_harbor"), store: store)
        model.saveDelay = .seconds(600)
        let window = ClickedWindow(
            ComposeView(model: model) {}.environment(store), width: 640, height: 620)
        try await waitUntil("it is open") { model.phase == .writing }
        try await waitUntil("its lines show") { window.views(NSTextField.self).contains { $0.isEditable } }
        let line = window.views(NSTextField.self).first { $0.isEditable }
        window.focus(try #require(line))
        try await waitUntil("it has the keyboard") { window.written != nil }
        window.type(begun)
        try await waitUntil("it is typed") { model.typed[.to] == begun }
        model.suggestions = people
        try await pause(.milliseconds(100))
        return (model, window)
    }

    @Test(arguments: [ClickedWindow.Key.enter, .tab])
    func whoeverWasFoundForFewerLettersIsNotTakenForMore(_ key: ClickedWindow.Key) async throws {
        let (model, window) = try await toLine("ann", found: [anna])
        defer { window.close() }
        for letter in "ika@home.example" { window.type(String(letter)) }
        try window.strike(key)
        try await waitUntil("somebody is on it") { !model.to.isEmpty }
        #expect(model.to == [Address(email: "annika@home.example")] && model.typed[.to] == nil)
    }

    @Test func returnTakesTheMarkedOneAndTheArrowsMarkAnother() async throws {
        let (model, window) = try await toLine("ann", found: [anna, annika])
        defer { window.close() }
        try window.strike(.enter)
        try await waitUntil("the first is on it") { model.to == [anna.address] }
        window.type("ann")
        try await waitUntil("it is typed") { model.typed[.to] == "ann" }
        model.suggestions = [anna, annika]
        try await pause(.milliseconds(100))
        try window.strike(.down)
        try await pause(.milliseconds(100))
        try window.strike(.enter)
        try await waitUntil("the other is on it too") { model.to == [anna.address, annika.address] }
    }

    /// Four mails that wait for an answer, the first two with one written, in the session's window.
    private func session(_ server: ComposeServer) async throws -> (ReplySession, ClickedWindow) {
        var data = SampleData.bundled
        for index in data.threads.indices where ["thr_1", "thr_2"].contains(data.threads[index].id) {
            data.threads[index].answerOwedBy = .you
        }
        let store = try await server.store(data)
        let items = [("thr_7", false), ("thr_1", true), ("thr_2", true), ("thr_16", true)]
        let session = ReplySession(items.map { .init(threadId: $0.0, owed: $0.1) }, store: store)
        let window = ClickedWindow(
            ReplySessionView(session: session) {}.environment(store), width: 680, height: 760, own: false)
        try await waitUntil("the first answer is there") { session.composer?.isAsDrafted == true }
        try await waitUntil("the second is written ahead") {
            server.requests.count { $0 == "POST /v1/drafts/ask" } == 2
        }
        server.advance(by: 1)
        return (session, window)
    }

    /// ⌘Return, once the window has drawn Send as one to press.
    private func send(_ window: ClickedWindow) async throws {
        try await waitUntil("Send takes the key") { (try? window.press(.send)) == true }
    }

    @Test func pressedTwiceItSendsOneAnswer() async throws {
        let server = ComposeServer()
        let (session, window) = try await session(server)
        defer { window.close() }
        try await send(window)
        try await waitUntil("the next one shows") { session.item?.threadId == "thr_1" }
        try await send(window)
        try await pause(.milliseconds(300))
        #expect(server.sent.map(\.threadId) == ["thr_7"] && session.item?.threadId == "thr_1")
        // Read, the next one goes too.
        server.advance(by: 1)
        try await send(window)
        try await waitUntil("it goes") { server.sent.map(\.threadId) == ["thr_7", "thr_1"] }
    }

    @Test func heldDownItSendsOneAnswer() async throws {
        let server = ComposeServer()
        let (session, window) = try await session(server)
        defer { window.close() }
        try await send(window)
        try await waitUntil("the next one shows") { session.item?.threadId == "thr_1" }
        // For two seconds, longer than any double press takes.
        for _ in 0..<20 {
            server.advance(by: 0.1)
            try window.press(.send, repeats: true)
            try await pause(.milliseconds(25))
        }
        try await pause(.milliseconds(200))
        #expect(server.sent.map(\.threadId) == ["thr_7"] && session.item?.threadId == "thr_1")
    }

    @Test func returnAnswersNoQuestionBeforeAnUnfinishedMailGoes() async throws {
        let server = ComposeServer()
        let store = try await server.store()
        let model = ComposeModel(.reply(threadId: "thr_7"), store: store)
        model.saveDelay = .seconds(600)
        let window = ClickedWindow(
            ComposeView(model: model) {}.environment(store), width: 640, height: 620, own: false)
        defer { window.close() }
        try await waitUntil("it is open") { model.phase == .writing }
        model.drafting.gaps = ["[price]"]
        model.body = "We can do it for [price] from March."
        try await send(window)
        try await waitUntil("it asks") { window.question != nil }
        let question = try #require(window.question)
        func buttons(_ view: NSView) -> [NSButton] {
            ((view as? NSButton).map { [$0] } ?? []) + view.subviews.flatMap(buttons)
        }
        let content = try #require(question.contentView)
        let keys = buttons(content).filter { !$0.title.isEmpty }
            .map { "\($0.title) \($0.keyEquivalent.debugDescription)" }
        #expect(Set(keys) == ["Send anyway \"\"", "Keep writing \"\\u{1B}\""])
        #expect(question.defaultButtonCell == nil && server.sent.isEmpty)
    }
}
