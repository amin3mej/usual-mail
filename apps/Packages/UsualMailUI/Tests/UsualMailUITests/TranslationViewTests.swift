import SwiftUI
import Testing

@testable import UsualMailKit
@testable import UsualMailUI

/// A mail in the person's language on its page (docs/contract-translating.md): its words, the languages to choose from,
/// and the button pressed.
@MainActor
struct TranslationViewTests {
    @Test func theLanguagesAreByNameAndEachIsOnce() {
        let choices = TranslationLanguage.choices
        #expect(choices.contains(TranslationLanguage.standard) && Set(choices).count == choices.count)
        let names = choices.map(TranslationLanguage.name)
        #expect(Set(names).count == names.count && names.first == "Arabic" && names.last == "Vietnamese")
        #expect(zip(choices, names).allSatisfy { $0 != $1 }, "each has a name")
        #expect(TranslationLanguage.name("pt-BR") == "Portuguese (Brazil)")
        #expect(TranslationLanguage.name("zh-Hans") == "Chinese, Simplified")
    }

    @Test func itsWords() {
        #expect(TranslationWords.shown(in: "en") == "Translated into English")
        #expect(TranslationWords.words(.already, in: "de") == "This mail is already in German.")
        #expect(TranslationWords.words(.partial, in: "de") == "Part of this mail stays as it was written.")
        #expect(
            TranslationWords.words(.failed("No."), in: "de") == "No." && TranslationWords.words(nil, in: "de") == nil)
        #expect(TranslationWords.news(MailTranslation(), in: "de") == nil)
    }

    /// Pressed, the translation takes the mail's place from its start, and pressed again the mail is back.
    @Test func pressingItShowsTheTranslationInTheMailsPlace() async throws {
        let server = ComposeServer()
        let store = try await server.store()
        let page = CGRect(x: 0, y: 0, width: 500, height: 700)
        let window = ClickedWindow(
            ReadingView(threadID: "thr_16")
                .environment(\.compose, ComposeAction { _ in })
                .modifier(TaskRowIndexing(cache: TaskRowIndex.Cache()))
                .environment(store)
                .unanimated()
                .background(.white),
            width: page.width, height: page.height)
        defer { window.close() }
        func ink(in place: CGRect) -> Int { ((try? Picture(window))?.count(in: place) { $0.luma < 130 }) ?? 0 }
        /// Where the last line of ink begins: the buttons'.
        func foot() -> CGFloat? {
            stride(from: page.height - 10, to: 0, by: -10).first {
                ink(in: CGRect(x: 0, y: $0, width: page.width, height: 10)) > 0
            }
        }
        let turn = Duration.milliseconds(250)
        try await waitUntil("the mail is drawn", every: turn) { ink(in: page) > 1_000 }
        try await pause(.milliseconds(300))
        let before = ink(in: page)
        let line = try #require(foot())
        // The last of the buttons.
        let right = try #require(
            stride(from: page.width - 10, to: 0, by: -10).first {
                ink(in: CGRect(x: $0, y: line - 10, width: 10, height: 20)) > 0
            })
        try window.click(right, line)
        try await waitUntil("the translation shows", every: turn) { ink(in: page) > before * 2 }
        let asked = server.requests.filter { $0.hasSuffix("/translate") }
        #expect(asked.count == 1)
        let end = try #require(foot())
        #expect(end > line + 50, "it is the longer one")
        try window.click(right - 20, end)
        try await waitUntil("the mail is back", every: turn) { ink(in: page) < before * 3 / 2 }
        #expect(server.requests.filter { $0.hasSuffix("/translate") } == asked)
    }

    /// The owner's words of 2026-12-29: "as title, we show a very short summary of the email, and then in the subtitle, we
    /// show the sender".
    @Test func shortTitlesOnHome() throws {
        let sample = SampleData.bundled
        var thread = try #require(sample.threads.first { $0.id == "thr_1" })
        let inbox = sample.inboxes.first { $0.id == thread.inboxId }
        let short = ShortWords(thread, inbox: inbox)
        #expect(short.title == "Contract renewal to confirm by Friday" && short.subtitle == "Dana Whitfield")
        // Not summarized yet, or from an older server: its subject.
        thread.gist = nil
        #expect(ShortWords(thread, inbox: inbox).title == "Contract renewal for 2027")
        thread.subject = ""
        thread.participants = []
        thread.sender = "dana@lumen.example"
        let bare = ShortWords(thread, inbox: nil)
        #expect(bare.title == "(no subject)" && bare.subtitle == "dana@lumen.example")
    }
}
