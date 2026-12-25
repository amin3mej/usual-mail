import SwiftUI
import UsualMailKit

extension View {
    /// Asks before a draft is deleted from a list or a conversation: its words are gone for good, and one that waits for
    /// its time doesn't go out.
    func asksToDelete(_ draft: Draft, _ asks: Binding<Bool>, in store: MailStore) -> some View {
        question(
            DeleteDraft.title, isPresented: asks, presenting: draft, words: DeleteDraft.words,
            button: { _ in "Delete" }, yes: { draft in Task { await store.deleteDraft(draft) } })
    }
}

enum DeleteDraft {
    static let title = "Delete this draft?"

    static func words(_ draft: Draft) -> String {
        let gone =
            draft.files?.isEmpty == false ? "Its words and files are gone for good." : "Its words are gone for good."
        return draft.state == .queued ? "It doesn't go out then. \(gone)" : gone
    }
}
