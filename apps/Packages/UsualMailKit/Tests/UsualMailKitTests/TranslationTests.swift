import Foundation
import Testing

@testable import UsualMailKit

/// An open mail in the person's language (docs/contract-translating.md): where it is offered, what is asked, what shows
/// while it does, and the way back.
@MainActor
struct TranslationTests {
    private let server = SampleServer()
    private let translation = MailTranslation()

    private func store() async throws -> MailStore {
        server.state.withLock { $0.translating = true }
        return try await composingStore(server)
    }

    private func messages(_ thread: String) -> [Message] { server.data.messages.filter { $0.threadId == thread } }

    private func answer(_ message: Message, _ change: (inout Translation) -> Void) {
        var translation = Translation(messageId: message.id, language: "de")
        change(&translation)
        server.state.withLock { $0.translations[message.id] = translation }
    }

    private var asks: [String: [String?]] { server.state.withLock { $0.translateAsks } }

    private func settled() async throws {
        try await waitUntil("the AI answered") { translation.phase != .asking }
    }

    @Test func itReadsWhatCoreSendsAndWritesWhatCoreTakes() throws {
        let given = try MailJSON.decoder().decode(
            Translation.self,
            from: Data(
                #"{"messageId":"msg_1","language":"de","html":"<p>Hallo</p>","subject":"Vertrag","partial":true,"ai":"working"}"#
                    .utf8))
        #expect(given.html == "<p>Hallo</p>" && given.subject == "Vertrag" && given.partial == true && given.hasWords)
        let none = try MailJSON.decoder().decode(
            Translation.self,
            from: Data(#"{"messageId":"msg_1","language":"en","ai":"paused","detail":"The AI is paused."}"#.utf8))
        #expect(none.ai == .paused && none.detail == "The AI is paused." && !none.hasWords)
        #expect(try encodedJSON(TranslateInput(language: "pt-BR")) == json(#"{"language":"pt-BR"}"#))
    }

    @Test func itIsOfferedWhereTheAITranslates() async throws {
        let store = try await store()
        let thread = try #require(store.lists.thread(id: "thr_1"))
        #expect(store.translates(thread))
        // Never a one-time code, nor mail in the trash.
        var other = thread
        other.category = .otp
        #expect(!store.translates(other))
        other = thread
        other.trashed = true
        #expect(!store.translates(other))
        store.aiStatus?.state = .paused
        #expect(store.translates(thread), "it says so when asked")
        store.aiStatus?.state = .notSetUp
        #expect(!store.translates(thread))
        // Nor on a server before 0.5.0.
        #expect(try await !composingStore(SampleServer()).translates(thread))
    }

    @Test func theOriginalStaysUntilTheTranslationIsHereAndComesBack() async throws {
        let store = try await store()
        var mail = try #require(messages("thr_1").last)
        mail.html = "<p>Hello</p>"
        answer(mail) { ($0.html, $0.subject) = ("<p>Hallo</p>", "Vertrag 2027") }
        let gate = server.hold("POST /v1/messages/\(mail.id)/translate")
        translation.press([mail], into: "de", on: store)
        #expect(translation.phase == .asking && translation.shown(mail) == mail && translation.subject == nil)
        await gate.open()
        try await settled()
        #expect(translation.phase == .translated && translation.note == nil && translation.subject == "Vertrag 2027")
        #expect(translation.shows(mail) && translation.shown(mail).html == "<p>Hallo</p>")
        #expect(translation.shown(mail).id == mail.id && translation.shown(mail).text == mail.text)

        translation.press([mail], into: "de", on: store)
        #expect(translation.phase == .original && translation.shown(mail) == mail && translation.subject == nil)
        // Again: from what it was told, at once.
        translation.press([mail], into: "de", on: store)
        #expect(translation.phase == .translated && asks == [mail.id: ["de"]])
        // A sender let in brings the same message back with its pictures: other words, so it is asked again.
        var pictured = mail
        pictured.html = "<p>Hello</p><img src=\"/v1/pictures/a\">"
        #expect(translation.shown(pictured) == pictured)
        translation.follow([pictured], into: "de", on: store)
        try await waitUntil("it was asked again") { translation.shows(pictured) }
        #expect(asks == [mail.id: ["de", "de"]])
    }

    @Test func aMessageUnfoldedWhileItShowsIsTranslatedToo() async throws {
        let store = try await store()
        let mails = messages("thr_1") + messages("thr_16")
        let (earlier, newest) = (try #require(mails.first), try #require(mails.last))
        answer(earlier) { ($0.text, $0.subject) = ("Früher", "Ein Betreff") }
        answer(newest) { ($0.text, $0.subject) = ("Neu", "Der Betreff") }
        translation.follow([earlier], into: "de", on: store)
        #expect(asks.isEmpty, "not before the person asks")
        translation.press([newest], into: "de", on: store)
        try await settled()
        #expect(translation.shown(newest).text == "Neu" && translation.shown(earlier) == earlier)
        translation.follow([earlier, newest], into: "de", on: store)
        #expect(translation.phase == .translated, "what shows stays")
        try await waitUntil("the earlier one is translated") { translation.shown(earlier).text == "Früher" }
        #expect(translation.subject == "Der Betreff", "the subject doesn't change under the person")
        #expect(asks == [earlier.id: ["de"], newest.id: ["de"]])
    }

    @Test func whatItCouldNotDoIsSaidBesideTheMail() async throws {
        let store = try await store()
        let mail = try #require(messages("thr_1").last)
        answer(mail) { $0.already = true }
        translation.press([mail], into: "de", on: store)
        try await settled()
        #expect(translation.phase == .original && translation.note == .already && !translation.shows(mail))
        translation.press([mail], into: "de", on: store)
        #expect(translation.note == .already && asks == [mail.id: ["de"]], "it stays so")

        let other = try #require(messages("thr_16").last)
        let second = MailTranslation()
        func ask() async throws {
            second.press([other], into: "de", on: store)
            #expect(second.phase == .asking && second.note == nil)
            try await waitUntil("the AI answered") { second.phase != .asking }
        }
        answer(other) { ($0.ai, $0.detail) = (.outOfCredit, "The account is out of credit.") }
        try await ask()
        #expect(second.phase == .original && second.note == .failed("The account is out of credit."))
        answer(other) { $0.detail = nil }
        try await ask()
        #expect(second.note == .failed(MailTranslation.noTranslation))
        server.failOnce(
            "POST /v1/messages/\(other.id)/translate",
            with: .error("rate_limited", "Try again shortly", status: 429))
        try await ask()
        #expect(second.note == .failed("The server has had too many tries. Wait a few minutes, then try again."))
        answer(other) { ($0.text, $0.partial) = ("Teil", true) }
        try await ask()
        #expect(second.phase == .translated && second.note == .partial)
        second.stop()
        #expect(second.note == nil)
    }

    @Test func pressedAgainWhileItAsksItStops() async throws {
        let store = try await store()
        let mail = try #require(messages("thr_1").last)
        answer(mail) { $0.text = "Hallo" }
        let route = "POST /v1/messages/\(mail.id)/translate"
        let gate = server.hold(route)
        translation.press([mail], into: "de", on: store)
        translation.press([mail], into: "de", on: store)
        #expect(translation.phase == .original)
        await gate.open()
        try await Task.sleep(for: .milliseconds(100))
        #expect(translation.phase == .original && !translation.shows(mail) && translation.note == nil)
    }

    @Test func aConversationCarriesItsGist() throws {
        var thread = try #require(server.data.threads.first { $0.id == "thr_1" })
        #expect(thread.gist == "Contract renewal to confirm by Friday")
        thread.gist = nil
        #expect(try !String(decoding: MailJSON.encoder().encode(thread), as: UTF8.self).contains("gist"))
    }
}
