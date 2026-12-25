import Foundation

/// A mail sent from this device, from Send until the person has seen how it went: what the strip at the window's foot
/// shows. A planned mail that failed is one too, whichever device planned it.
public struct OutgoingMail: Hashable, Sendable, Identifiable {
    public enum State: Hashable, Sendable {
        /// Held by the server so it can be taken back, until then by this device's clock.
        case held(until: Date)
        /// Waiting for the time the person chose.
        case planned(Date)
        /// Going out: it can't be taken back any more.
        case going
        /// Sent, with what the mailbox had to say about it, if anything.
        case sent(note: String?)
        /// Not sent, and why. The draft is still there.
        case failed(String)
    }

    /// The draft's id.
    public let id: String
    public let inboxId: String
    /// Whom it goes to, in a few words.
    public let people: String
    public internal(set) var state: State
    /// Its turn among everything the person asked for (`MailStore.nextAsk`).
    let order: Int

    init(_ draft: Draft, state: State, order: Int = 0) {
        self.init(
            draft.id, inboxId: draft.inboxId, people: draft.to + draft.cc + draft.bcc, state: state, order: order)
    }

    init(_ id: String, inboxId: String, people: [Address], state: State, order: Int = 0) {
        self.id = id
        self.inboxId = inboxId
        self.people = people.inWords
        self.state = state
        self.order = order
    }

    /// Whether it can still be taken back.
    public var canBeTakenBack: Bool {
        switch state {
        case .held, .planned: true
        case .going, .sent, .failed: false
        }
    }

    /// Whether it can be taken back at `now`, by this device's clock: one held only until its time is over, though the
    /// server hasn't said yet that it goes out.
    func isHeld(at now: Date) -> Bool {
        if case .held(let until) = state { now < until } else { canBeTakenBack }
    }
}
