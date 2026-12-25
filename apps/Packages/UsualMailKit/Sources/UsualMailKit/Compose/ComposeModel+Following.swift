import Foundation

// A draft somebody else changes while a composer has it open: another device of the person's, or an agent, which may
// change a draft of its own until a person does. What goes out is what stands on the screen (docs/contract-sending.md),
// so the composer shows the newer words, and Send names the version it shows. And what became of a draft when no answer
// or event has said so: the server is asked.

extension ComposeModel {
    /// Send pressed this soon after other words took the place of these is about the ones before.
    static let justReplaced: TimeInterval = 2

    /// The server has a newer copy. With nothing unsaved here it shows, and one an agent changed says so. What is
    /// unsaved stays: the next save finds out what to do with it (`ComposeModel+Saving`).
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
            if draft.isAnAgents { problem = Self.changed(draft) }
        // Sent from here, though no answer said so, or from another device.
        case (.writing, .queued), (.writing, .sending), (.writing, .sent):
            guard !isUnsettled else {
                newer = draft
                return
            }
            showGoing(draft)
        // Taken back, or given another time, on another device; or taken back in the strip while this still said it
        // goes out.
        case (.planned, .draft), (.planned, .failed), (.gone(Self.onItsWay), .draft), (.gone(Self.onItsWay), .failed):
            load(draft)
            phase = .writing
        case (.planned, .queued), (.planned, .sending), (.planned, .sent): showGoing(draft)
        default: break
        }
    }

    /// Shows the newer copy that came while something of this one was on its way, unless that is newer still.
    func followWaiting() {
        guard let draft = newer else { return }
        newer = nil
        follow(draft)
    }

    /// Its draft is gone and no event said why, as a refresh finds. Sent: the composer says so. One that was deleted stays
    /// here, until it is saved or sent again.
    func followLoss() async {
        guard let id = draftId, waitsForNews, case .sent(let draft) = try? await standing(of: id), id == draftId,
            waitsForNews
        else { return }
        pickUp(sent: draft)
        phase = .gone(Self.alreadySent)
    }

    private var waitsForNews: Bool {
        switch phase {
        case .writing: !isUnsettled
        case .planned: true
        default: false
        }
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
        input()?.isSaid(by: draft) == true && serverFiles == (draft.files ?? [])
    }

    static let filesChanged = "The files on this draft were just changed. Look at them before you send it."

    /// Says so when the draft has other files than show here, as a save or a file going up over it finds. What Send was
    /// pressed on had others, so it waits for the person to look. A file this composer is putting on it is no news.
    func noticeFiles(of draft: Draft) {
        let there = draft.files ?? []
        let shown = Set(serverFiles.map(\.id))
        var own = pendingFiles.filter { $0.state == .adding }.map(\.size)
        let hasOthers = there.contains { file in
            guard !shown.contains(file.id) else { return false }
            guard let index = own.firstIndex(of: file.size) else { return true }
            own.remove(at: index)
            return false
        }
        guard hasOthers || !shown.isSubset(of: there.map(\.id)) else { return }
        replaced = (store.now, Self.filesChanged)
        problem = Self.filesChanged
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

    // MARK: What became of it

    /// Where a draft stands, as the server says.
    enum Standing {
        /// There to be written on.
        case open(Draft)
        /// Waiting for its time, or going out.
        case going(Draft)
        /// Sent. The draft is there for another day when the mailbox had something to say about it.
        case sent(Draft?)
        case deleted
    }

    func standing(of id: String) async throws -> Standing {
        do {
            let draft = try await store.client.draft(id: id)
            switch draft.state {
            case .draft, .failed, .unknown: return .open(draft)
            case .queued, .sending: return .going(draft)
            case .sent: return .sent(draft)
            }
        } catch let error as APIError where error.code == .conflict {
            return .sent(nil)
        } catch let error as APIError where error.code == .notFound {
            return .deleted
        }
    }

    /// Whether a draft says what this composer loaded, saved or tried to save: nobody else's words are in it.
    func isOurs(_ draft: Draft) -> Bool { known.contains { $0.isSaid(by: draft) } }

    /// Shows the mail on its way: waiting for its time, or gone.
    func showGoing(_ draft: Draft) {
        let sentHere = unansweredSend != nil
        pickUp(draft)
        load(draft)
        phase =
            switch draft.state {
            case .queued where !sentHere: .planned(draft.sendAt ?? store.now)
            case .sent: .gone(Self.alreadySent)
            default: .gone(Self.onItsWay)
            }
    }

    /// The Send that got no answer had reached the server all the same: the strip shows the mail after all.
    func pickUp(_ draft: Draft) {
        guard let send = unansweredSend else { return }
        unansweredSend = nil
        store.track(draft, heldUntil: send.heldUntil)
    }

    func pickUp(sent draft: Draft?) {
        if let draft { return pickUp(draft) }
        guard unansweredSend != nil, let draftId, let inboxId else { return }
        unansweredSend = nil
        store.trackSent(draftId, inboxId: inboxId, people: recipients)
    }
}

extension Draft {
    /// Whether an agent wrote it, or changed it last.
    var isAnAgents: Bool { if case .agent = createdBy { true } else { false } }
}

extension MailStore {
    /// After a refresh: shows what changed of the drafts open here, should the events that say so have been missed.
    func followDrafts() async {
        for model in composers.all {
            guard let id = model.draftId else { continue }
            if let draft = try? await local.draft(id: id) { model.follow(draft) } else { await model.followLoss() }
        }
    }
}
