import SwiftUI
import UsualMailKit

/// Translate, after the ways to answer at the foot of an open mail (the owner's words of 2026-12-29: "another text
/// button, which shows the translation of the email instead of the email text"): the mail in the language chosen in
/// Settings, written by the server's AI. Its icon turns while the AI writes, when pressing it stops that; once the
/// translation shows it is Original, the way back.
struct TranslateButton: View {
    let phase: MailTranslation.Phase
    let language: String
    let press: () -> Void

    var body: some View {
        Button(action: press) {
            TextButtonLabel(
                title: phase == .translated ? "Original" : "Translate", icon: .translate, waits: phase == .asking)
        }
        .buttonStyle(PlainControlStyle())
        .accessibilityLabel(phase == .asking ? "Stop translating" : phase == .translated ? "Original" : "Translate")
        .accessibilityHint(phase == .asking ? "" : explained)
    }

    private var explained: String {
        switch phase {
        case .original: "Shows this mail in \(TranslationLanguage.name(language))"
        case .asking: "Stop translating"
        case .translated: "Shows this mail as it was written"
        }
    }
}
