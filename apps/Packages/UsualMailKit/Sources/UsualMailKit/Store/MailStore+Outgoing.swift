import Foundation

// Mails on their way: from Send until the person has seen how each went (`outgoing`). The server's events say it
// (`draft.changed`); a refresh does when they were missed, as when the phone was locked right after Send.

extension MailStore {
    /// The one the strip shows: the newest that Undo still takes back, which is over in seconds, else the newest that
    /// didn't go, else the newest.
    public var shownOutgoing: OutgoingMail? {
        let now = clock()
        let held = outgoing.last { if case .held(let until) = $0.state { now < until } else { false } }
        let failed = outgoing.last { if case .failed = $0.state { true } else { false } }
        return held ?? failed ?? outgoing.last
    }

    /// The person has seen how it went, or opened it.
    public func forgetOutgoing(_ id: String) {
        outgoing.removeAll { $0.id == id }
    }

    /// A mail sent from here that no answer said was sent, and its draft is gone with it: the strip says that it went.
    func trackSent(_ id: String, inboxId: String, people: [Address]) {
        guard !outgoing.contains(where: { $0.id == id }) else { return }
        outgoing.append(OutgoingMail(id, inboxId: inboxId, people: people, state: .sent(note: nil), order: nextAsk()))
    }

    /// Follows a mail just sent. `heldUntil`: how long the server was asked to hold it for taking back.
    func track(_ draft: Draft, heldUntil: Date?) {
        let now = clock()
        let state: OutgoingMail.State? =
            switch draft.state {
            case .queued:
                // By this device's clock: the server's may be off.
                if let heldUntil {
                    .held(until: heldUntil)
                } else {
                    .planned(draft.sendAt ?? now)
                }
            case .sending: .going
            case .sent: .sent(note: draft.note)
            case .failed: .failed(draft.error ?? "")
            case .draft, .unknown: nil
            }
        guard let state else { return }
        let mail = OutgoingMail(draft, state: state, order: nextAsk())
        if let index = outgoing.firstIndex(where: { $0.id == draft.id }) {
            switch outgoing[index].state {
            // An event came before the answer, and says more.
            case .going where mail.canBeTakenBack, .sent where mail.canBeTakenBack: return
            default: outgoing[index] = mail
            }
        } else {
            outgoing.append(mail)
        }
        if case .held(let until) = state { askLater(draft.id, after: until) }
    }

    /// What the server says about a draft, from an event: how an outgoing mail is doing, or that a planned one failed.
    /// `before`: the draft as this device had it.
    func follow(_ draft: Draft, before: Draft?) {
        guard let index = outgoing.firstIndex(where: { $0.id == draft.id }) else {
            // Planned here or on another device, and now it didn't go.
            if draft.state == .failed, let before, before.state == .queued || before.state == .sending {
                outgoing.append(OutgoingMail(draft, state: .failed(draft.error ?? ""), order: nextAsk()))
            }
            return
        }
        switch draft.state {
        // Taken back, on another device.
        case .draft: outgoing.remove(at: index)
        case .sending: outgoing[index].state = .going
        case .sent: outgoing[index].state = .sent(note: draft.note)
        case .failed: outgoing[index].state = .failed(draft.error ?? "")
        case .queued, .unknown: break
        }
    }

    /// A draft is gone: a sent one's end, or a planned one deleted on another device.
    func followRemoval(of id: String) {
        guard let index = outgoing.firstIndex(where: { $0.id == id }) else { return }
        switch outgoing[index].state {
        case .sent, .failed: break
        case .going: outgoing[index].state = .sent(note: nil)
        case .held, .planned: outgoing.remove(at: index)
        }
    }

    /// After a refresh: how the mails under way went, when their events were missed. One whose time has come and whose
    /// draft the server no longer keeps has been sent; should it still be on its way and fail, the event says so.
    func settleOutgoing() async {
        let now = clock()
        for mail in outgoing {
            let due: Bool =
                switch mail.state {
                case .held(let until): until <= now
                case .planned(let date): date <= now
                case .going: true
                case .sent, .failed: false
                }
            guard due else { continue }
            if let draft = try? await local.draft(id: mail.id) {
                follow(draft, before: nil)
            } else if let index = outgoing.firstIndex(where: { $0.id == mail.id }) {
                outgoing[index].state = .sent(note: nil)
            }
        }
    }

    /// Once the hold has passed and no event has said how the mail went, asks: the stream may be down.
    private func askLater(_ id: String, after until: Date) {
        let wait = max(until.timeIntervalSince(clock()), 0) + 5
        Task { [weak self] in
            try? await Task.sleep(for: .seconds(wait))
            guard let self, let mail = outgoing.first(where: { $0.id == id }) else { return }
            switch mail.state {
            case .held, .going: await refresh()
            case .planned, .sent, .failed: break
            }
        }
    }
}
