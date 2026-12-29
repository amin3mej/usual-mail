import Foundation
import Observation

/// An open mail in the person's language, once they ask for it (docs/contract-translating.md): each message that stands
/// open is translated by the server's AI and shown in its place, until the person wants the original back. Kept here
/// alone, for as long as the mail is open, so going back and forth asks the AI once.
@MainActor @Observable
public final class MailTranslation {
    public enum Phase: Hashable, Sendable {
        /// The mail as it was written.
        case original
        /// The AI is asked; the mail stays as it was written meanwhile.
        case asking
        case translated
    }

    /// What there is to say of it beside the mail.
    public enum Note: Hashable, Sendable {
        /// It is written in that language already.
        case already
        /// Part of it stays as it was written.
        case partial
        /// Why there is no translation, or not of all of it.
        case failed(String)
    }

    public private(set) var phase = Phase.original
    /// The subject, translated, while the translation shows.
    public var subject: String? { phase == .translated ? translatedSubject : nil }

    /// A translation, and the words it is of: a sender let in brings the same message back with its pictures.
    private struct Answer {
        let message: Message
        let translation: Translation

        func isOf(_ other: Message) -> Bool { message.html == other.html && message.text == other.text }
    }

    static let noTranslation = "The AI had no translation this time. Try again."

    private var answers: [String: Answer] = [:]
    private var failures: [String: String] = [:]
    /// The first one that came, so it doesn't change with each message unfolded.
    private var translatedSubject: String?
    @ObservationIgnored private var asks: [String: Task<Void, Never>] = [:]

    public init() {}

    /// The button: from the original it asks for the messages that stand open, or shows what it was told before; while it
    /// asks it stops; and from the translation it goes back to the original.
    public func press(_ open: [Message], into language: String, on store: MailStore) {
        guard phase == .original else { return stop() }
        failures = [:]
        phase = .asking
        ask(open, into: language, on: store)
        settle()
    }

    /// The messages that stand open now: while the translation shows, one just unfolded or just come is translated too.
    public func follow(_ open: [Message], into language: String, on store: MailStore) {
        guard phase == .translated else { return }
        ask(open, into: language, on: store)
    }

    /// Back to the original, waiting for nothing.
    public func stop() {
        asks.values.forEach { $0.cancel() }
        asks = [:]
        failures = [:]
        phase = .original
    }

    /// Whether `message` shows in the person's language.
    public func shows(_ message: Message) -> Bool {
        phase == .translated && answer(to: message)?.hasWords == true
    }

    /// `message` as it shows now: with its translated words while the translation shows.
    public func shown(_ message: Message) -> Message {
        guard phase == .translated, let answer = answer(to: message) else { return message }
        var shown = message
        if let html = answer.html {
            shown.html = html
        } else if let text = answer.text {
            shown.text = text
        }
        return shown
    }

    public var note: Note? {
        if phase == .asking { return nil }
        if let failure = failures.min(by: { $0.key < $1.key }) { return .failed(failure.value) }
        let given = answers.values.map(\.translation)
        if phase == .translated { return given.contains { $0.partial == true } ? .partial : nil }
        return !given.isEmpty && !given.contains(where: \.hasWords) ? .already : nil
    }

    private func answer(to message: Message) -> Translation? {
        guard let answer = answers[message.id], answer.isOf(message) else { return nil }
        return answer.translation
    }

    private func ask(_ messages: [Message], into language: String, on store: MailStore) {
        for message in messages where answer(to: message) == nil && asks[message.id] == nil {
            asks[message.id] = Task { [weak self, weak store, client = store.client] in
                let result: Result<Translation, any Error>
                do {
                    result = .success(
                        try await client.translate(messageId: message.id, TranslateInput(language: language)))
                } catch {
                    result = .failure(error)
                }
                guard !Task.isCancelled else { return }
                if case .failure(let error as APIError) = result, error.code == .unauthorized {
                    store?.onUnauthorized?()
                }
                self?.take(result, of: message)
            }
        }
    }

    private func take(_ result: Result<Translation, any Error>, of message: Message) {
        asks[message.id] = nil
        switch result {
        case .success(let translation) where translation.hasWords || translation.already == true:
            failures[message.id] = nil
            answers[message.id] = Answer(message: message, translation: translation)
            if translatedSubject == nil, let subject = translation.subject, !subject.isEmpty {
                translatedSubject = subject
            }
        case .success(let translation): failures[message.id] = translation.detail ?? Self.noTranslation
        case .failure(let error): failures[message.id] = (error as? APIError)?.message ?? error.localizedDescription
        }
        settle()
    }

    /// Once every message has its answer, the translation shows, if there is one of any.
    private func settle() {
        guard phase == .asking, asks.isEmpty else { return }
        phase = answers.values.contains { $0.translation.hasWords } ? .translated : .original
    }
}

extension MailStore {
    /// Whether the server's AI translates a mail when asked: it says it can (`ServerInfo.translating`), and it is set up.
    /// One that is paused or in trouble says so when asked.
    public var translatesMail: Bool { asksAI(serverInfo?.translating) }

    /// Whether `thread`'s mail can be translated: not a one-time code, and nothing in the trash, which the server never
    /// sends to the AI.
    public func translates(_ thread: MailThread) -> Bool {
        translatesMail && thread.category != .otp && !thread.trashed
    }

    /// Whether the person can ask the server's AI for something it says it does.
    func asksAI(_ does: Bool?) -> Bool {
        guard does == true, let state = aiStatus?.state else { return false }
        return state != .notSetUp
    }
}
