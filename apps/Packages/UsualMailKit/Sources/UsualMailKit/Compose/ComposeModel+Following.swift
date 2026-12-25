import Foundation

// A draft somebody else changes while a composer has it open: another device of the person's, or an agent, which may
// change a draft of its own until a person does. What goes out is what stands on the screen (docs/contract-sending.md),
// so the composer shows the newer words, and Send names the version it shows.

extension ComposeModel {
    /// Send pressed this soon after other words took the place of these is about the ones before.
    static let justReplaced: TimeInterval = 2

    /// The server has a newer copy. With nothing unsaved here it shows, and one an agent changed says so. What is
    /// unsaved stays, and is saved over it.
    func follow(_ draft: Draft) {
        guard draft.id == draftId, draft.version > version else { return }
        switch (phase, draft.state) {
        case (.writing, .draft), (.writing, .failed):
            // A file on its way up shows as such until its answer is here, whatever an event says first.
            guard !needsSaving, uploading == nil else {
                newer = draft
                return
            }
            guard replace(with: draft) else { return }
            if case .agent = draft.createdBy { problem = Self.changed(draft) }
        // Taken back, or given another time, on another device.
        case (.planned, .draft), (.planned, .failed):
            load(draft)
            phase = .writing
        case (.planned, .queued):
            load(draft)
            phase = .planned(draft.sendAt ?? store.now)
        default: break
        }
    }

    /// Shows the newer copy that came while something of this one was on its way, unless that is newer still.
    func followWaiting() {
        guard let draft = newer else { return }
        newer = nil
        follow(draft)
    }

    /// Shows the server's copy in the place of what stands here. False when that says the same already.
    func replace(with draft: Draft) -> Bool {
        guard !shows(draft) else {
            take(draft)
            return false
        }
        load(draft)
        replaced = (store.now, Self.changed(draft))
        return true
    }

    /// Whether this is the mail as it stands here, its files too.
    func shows(_ draft: Draft) -> Bool {
        inboxId == draft.inboxId && (from == nil || from == draft.from) && to == draft.to && cc == draft.cc
            && bcc == draft.bcc && subject == draft.subject && body == draft.body
            && (kind != .reply || quote == (draft.quote ?? false)) && serverFiles == (draft.files ?? [])
    }

    static func changed(_ draft: Draft) -> String {
        let who =
            switch draft.createdBy {
            case .agent(_, let name) where !name.isEmpty: "\(name) just changed this draft."
            case .agent: "An agent just changed this draft."
            default: "This draft was just changed on another device."
            }
        return "\(who) Read it again before you send it."
    }
}

extension MailStore {
    /// After a refresh: shows what changed of the drafts open here, should the events that say so have been missed.
    func followDrafts() async {
        for model in composers.all {
            guard let id = model.draftId, let draft = try? await local.draft(id: id) else { continue }
            model.follow(draft)
        }
    }
}
