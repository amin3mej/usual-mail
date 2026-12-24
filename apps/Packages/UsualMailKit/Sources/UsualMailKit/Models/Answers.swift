import Foundation

/// Who owes the answer to a thread's newest mail (`AnswerOwedBy` in core's `answers.ts`; docs/contract-answers.md; the
/// owner's order of 2026-12-23): `you`, the person whose inbox it is, or `them`, whoever the inbox wrote to. The server
/// decides it, and only once the mail has waited long enough, so an app needs no clock: the wait began at
/// `MailThread.lastMessageAt`.
public enum AnswerOwedBy: OpenEnum, CodingKeyRepresentable {
    case you, them
    case unknown(String)

    public static let known: [AnswerOwedBy] = [.you, .them]

    public var rawValue: String {
        switch self {
        case .you: "you"
        case .them: "them"
        case .unknown(let raw): raw
        }
    }

    /// The list's name, as every interface shows it (`ANSWER_LIST_NAMES` in core). Nil for one this app doesn't know.
    public var listName: String? {
        switch self {
        case .you: "You owe a reply"
        case .them: "They owe you a reply"
        case .unknown: nil
        }
    }
}
