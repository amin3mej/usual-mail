import Foundation

// Mirrors of `TranslateInput` and `Translation` in `core/src/translating.ts` (docs/contract-translating.md): one mail in the
// person's language, written by the server's AI when they ask for it.

/// What a translation is asked with (`TranslateInput` in core). Person only, and only when the person asks.
public struct TranslateInput: Codable, Hashable, Sendable {
    /// The language to translate into, as a language tag: "en", "pt-BR". Nil: English.
    public var language: String?

    public init(language: String? = nil) {
        self.language = language
    }
}

/// One message in the person's language (`Translation` in core). The server saves nothing of it.
public struct Translation: Codable, Hashable, Sendable {
    public var messageId: String
    public var language: String
    /// Its HTML, cleaned as `Message.html` is. Nil for a message shown as text, and when there is no translation.
    public var html: String?
    /// Its text, for a message shown as text.
    public var text: String?
    /// Its conversation's subject.
    public var subject: String?
    /// True: it is written in that language already.
    public var already: Bool?
    /// True: part of it stays as it was written.
    public var partial: Bool?
    /// `working` when the AI answered this ask; otherwise why it wasn't asked or didn't answer.
    public var ai: AiState
    /// Why there is no translation, for a person to act on.
    public var detail: String?

    public init(
        messageId: String, language: String = "en", html: String? = nil, text: String? = nil, subject: String? = nil,
        already: Bool? = nil, partial: Bool? = nil, ai: AiState = .working, detail: String? = nil
    ) {
        self.messageId = messageId
        self.language = language
        self.html = html
        self.text = text
        self.subject = subject
        self.already = already
        self.partial = partial
        self.ai = ai
        self.detail = detail
    }

    /// Whether there are words to show in the message's place.
    public var hasWords: Bool { html != nil || text != nil }
}
