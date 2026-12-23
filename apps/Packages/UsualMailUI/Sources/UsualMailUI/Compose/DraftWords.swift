import Foundation
import UsualMailKit

/// A draft in words, on Drafts and under the mail it answers.
enum DraftWords {
    /// "To Maya Kim and Sam Ortiz", "To no one yet"; an agent's says whose it is: "Claude's draft to Maya Kim".
    static func people(_ draft: Draft) -> String {
        let everyone = (draft.to + draft.cc + draft.bcc).inWords
        let to = everyone.isEmpty ? "to no one yet" : "to \(everyone)"
        guard let writer = writer(draft) else { return to.prefix(1).uppercased() + to.dropFirst() }
        return "\(writer)'s draft \(to)"
    }

    /// Who wrote it when the person didn't: an agent's name, or the server's own AI.
    static func writer(_ draft: Draft) -> String? {
        switch draft.createdBy {
        case .agent(_, let name): name.isEmpty ? "An agent" : name
        case .ai: "The AI"
        case .person, .rule, .system, .unknown: nil
        }
    }

    /// Its first words, else the names of its files, else nothing.
    static func preview(_ draft: Draft) -> String {
        let line = draft.body.split(whereSeparator: \.isNewline)
            .map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }.joined(separator: " ")
        if !line.isEmpty { return line }
        return (draft.files ?? []).map(\.filename).joined(separator: ", ")
    }

    /// A row's line on Drafts: whom it goes to, then its first words.
    static func line(_ draft: Draft) -> String {
        [people(draft), preview(draft)].filter { !$0.isEmpty }.joined(separator: " - ")
    }

    /// Why one that failed didn't go: the server's words, a plain sentence without any.
    static func failure(_ draft: Draft) -> String? {
        guard draft.state == .failed else { return nil }
        return draft.error.flatMap { $0.isEmpty ? nil : $0 } ?? "It didn't go out."
    }

    /// Over a draft under the mail it answers: how it stands.
    static func title(_ draft: Draft, now: Date) -> String {
        switch draft.state {
        case .queued:
            draft.sendAt.map { "Goes out \(SendWords.day($0, now: now))" } ?? "Waiting to go out"
        case .sending: "Sending…"
        case .sent: "Sent"
        case .failed: "This didn't go out"
        case .draft, .unknown:
            writer(draft).map { "\($0) wrote an answer for you" } ?? "Your unfinished answer"
        }
    }

    /// The button that opens it; nil where there is nothing left to do.
    static func action(_ draft: Draft) -> String? {
        switch draft.state {
        case .draft, .unknown: writer(draft) == nil ? "Go on writing" : "Read and send"
        case .queued, .failed: "Open"
        case .sending, .sent: nil
        }
    }
}

/// Drafts' sections: what didn't go out first, then what waits for its time, the soonest first, then what isn't
/// finished, the last touched first (the copy's order).
enum DraftSections {
    static func sections(_ drafts: [Draft]) -> [(title: String, rows: [Draft])] {
        let waiting = drafts.filter { $0.state == .queued }
            .sorted { ($0.sendAt ?? .distantFuture, $0.id) < ($1.sendAt ?? .distantFuture, $1.id) }
        return [
            ("Didn't go out", drafts.filter { $0.state == .failed }),
            ("Going out later", waiting),
            ("Not finished", drafts.filter { $0.state != .failed && $0.state != .queued }),
        ]
    }
}
