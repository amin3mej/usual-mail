import Foundation

extension MailStore {
    /// Whether this server works out who owes an answer (docs/contract-answers.md): it says so (`ServerInfo.answers`), or
    /// its counts count them, which the copy keeps, so To reply shows both lists offline too and doesn't wait for the
    /// server's info. A server before 0.4.0 has neither: To reply shows its stack alone there.
    public var hasAnswers: Bool {
        serverInfo?.answers == true || counts?.all.answers != nil
    }
}
