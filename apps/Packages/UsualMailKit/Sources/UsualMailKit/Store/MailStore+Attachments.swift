import Foundation

extension MailStore {
    /// Why a file of a mail didn't come, in words: a paused inbox's own.
    func fileWords(_ error: any Error, _ file: MailFile) -> String {
        guard let refusal = error as? APIError else { return error.localizedDescription }
        if refusal.code == .unauthorized { onUnauthorized?() }
        if refusal.code == .conflict, let inbox = lists.inbox(id: file.inboxId), inbox.isPaused {
            return inbox.pausedWords(.fetchingFile)
        }
        return refusal.message
    }
}
