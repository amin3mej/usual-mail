import Foundation
import UsualMailKit

/// The language mail is translated into (docs/contract-translating.md): a choice of this device's, English until the person
/// makes another in Settings (the owner's words of 2026-12-29).
enum TranslationLanguage {
    static let key = "translation.language"
    static let standard = "en"

    /// The languages to choose from, as language tags.
    private static let tags = [
        "ar", "bg", "bn", "ca", "cs", "da", "de", "el", "en", "es", "et", "fa", "fi", "fr", "gu", "he", "hi", "hr",
        "hu", "id",
        "it", "ja", "ko", "lt", "lv", "mr", "ms", "nb", "nl", "pl", "pt-BR", "pt-PT", "ro", "ru", "sk", "sl", "sr",
        "sv",
        "sw", "ta", "te", "th", "tr", "uk", "ur", "vi", "zh-Hans", "zh-Hant",
    ]

    /// By name.
    static let choices = tags.sorted { name($0).localizedStandardCompare(name($1)) == .orderedAscending }

    /// Its name in the app's own language: "German", "Portuguese (Brazil)".
    static func name(_ tag: String) -> String {
        Locale(identifier: "en_GB").localizedString(forIdentifier: tag) ?? tag
    }
}

/// The words about a mail's translation.
enum TranslationWords {
    /// Over a mail that shows in another language than it was written in.
    static func shown(in language: String) -> String { "Translated into \(TranslationLanguage.name(language))" }

    /// Beside the button: what there is to say, if anything.
    static func words(_ note: MailTranslation.Note?, in language: String) -> String? {
        switch note {
        case .already: "This mail is already in \(TranslationLanguage.name(language))."
        case .partial: "Part of this mail stays as it was written."
        case .failed(let why): why
        case nil: nil
        }
    }

    /// What VoiceOver says when the mail changes, or doesn't.
    @MainActor
    static func news(_ translation: MailTranslation, in language: String) -> String? {
        let note = words(translation.note, in: language)
        guard translation.phase == .translated else { return note }
        return [shown(in: language) + ".", note].compactMap(\.self).joined(separator: " ")
    }
}
