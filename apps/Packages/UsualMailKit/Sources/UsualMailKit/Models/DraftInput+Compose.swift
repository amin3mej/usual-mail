import Foundation

extension DraftInput {
    /// An answer to `message`, a mail of `inbox`, in its conversation: to where its sender asks for answers (Reply-To),
    /// else to them, and with `all` a copy to everyone else on it. An answer to the inbox's own mail goes to the people
    /// that went to. The inbox's own addresses are left out, and nobody is named twice; mail to oneself alone goes back
    /// to oneself. It goes out from the address the mail came to, with that mail quoted under it. MCP's `write_draft`
    /// follows the same rules (`replyRecipients`).
    public static func reply(to message: Message, in inbox: Inbox?, all: Bool = false) -> DraftInput {
        let own = Set(inbox?.sendAddresses.map(\.email) ?? [])
        var named = own
        func once(_ list: [Address]) -> [Address] {
            list.filter { named.insert($0.email.lowercased()).inserted }
        }
        let asked = message.replyTo.flatMap { $0.isEmpty ? nil : $0 } ?? [message.from]
        var to = once(message.outgoing ? message.to : asked)
        let cc = all ? once(message.to + message.cc) : []
        if to.isEmpty, cc.isEmpty { to = asked }
        return DraftInput(
            inboxId: message.inboxId, threadId: message.threadId, inReplyToMessageId: message.id,
            from: inbox?.replyAddress(to: message).email, to: to, cc: cc, bcc: [],
            subject: prefixed(message.subject, "Re:", unless: ["re:"]), body: "", quote: true)
    }

    /// `message`, a mail of `inbox`, passed on: a conversation of its own, to nobody yet. The server puts the mail
    /// under the person's words and its files along (docs/contract-sending.md, "What goes out").
    public static func forward(_ message: Message, from inbox: Inbox?) -> DraftInput {
        DraftInput(
            inboxId: message.inboxId, from: inbox?.sendAddresses.first?.email, to: [], cc: [], bcc: [],
            subject: prefixed(message.subject, "Fwd:", unless: ["fwd:", "fw:"]), body: "", forwardOf: message.id)
    }

    /// A saved draft, to change and save again under its own id.
    public init(editing draft: Draft) {
        self.init(
            id: draft.id, inboxId: draft.inboxId, threadId: draft.threadId,
            inReplyToMessageId: draft.inReplyToMessageId, from: draft.from, to: draft.to, cc: draft.cc, bcc: draft.bcc,
            subject: draft.subject, body: draft.body, quote: draft.quote, forwardOf: draft.forwardOf)
    }

    /// What `draft` says, whole: also whether the answered mail goes along.
    init(saying draft: Draft) {
        self.init(editing: draft)
        quote = draft.quote ?? false
    }

    /// Whether `draft` says this: where it goes out from and to, its subject and its words. Its files aside.
    func isSaid(by draft: Draft) -> Bool {
        inboxId == draft.inboxId && (from == nil || from == draft.from) && to == draft.to && (cc ?? []) == draft.cc
            && (bcc ?? []) == draft.bcc && subject == draft.subject && body == draft.body
            && (quote == nil || quote == (draft.quote ?? false))
    }

    /// `prefix` and the subject, unless it already starts with one of `present`.
    private static func prefixed(_ subject: String, _ prefix: String, unless present: [String]) -> String {
        let subject = subject.trimmingCharacters(in: .whitespacesAndNewlines)
        if present.contains(where: subject.lowercased().hasPrefix) { return subject }
        return subject.isEmpty ? prefix : "\(prefix) \(subject)"
    }

    /// Everyone it goes to, in lower case.
    var recipients: Set<String> {
        Set((to + (cc ?? []) + (bcc ?? [])).map { $0.email.lowercased() })
    }
}

extension ThreadDetail {
    /// The mail an answer to the conversation answers: the newest someone else sent, else the newest.
    public var answered: Message? {
        messages.last { !$0.outgoing } ?? messages.last
    }

    /// Whether its messages reach the conversation's newest mail. A device learns of new mail with the thread, and gets
    /// the message itself only when the thread is opened.
    var holdsNewest: Bool {
        messages.last.map { $0.date >= thread.lastMessageAt } ?? false
    }
}

extension Message {
    /// Whether answering everyone reaches more people than answering its sender.
    public func hasOthers(in inbox: Inbox?) -> Bool {
        DraftInput.reply(to: self, in: inbox, all: true).recipients
            != DraftInput.reply(to: self, in: inbox).recipients
    }
}

extension [Address] {
    /// A few words for whom a mail goes to: "Dana Whitfield", "Dana Whitfield and Priya Shah", "Dana Whitfield and 3
    /// others".
    public var inWords: String {
        switch count {
        case 0: ""
        case 1: self[0].displayName
        case 2: "\(self[0].displayName) and \(self[1].displayName)"
        default: "\(self[0].displayName) and \(count - 1) others"
        }
    }
}
