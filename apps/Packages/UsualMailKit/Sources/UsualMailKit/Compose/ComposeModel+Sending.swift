import Foundation

extension ComposeModel {
    /// Whether Send can be pressed: there is someone to send to, or something typed that may be them, and an answer says
    /// something or carries a file.
    public var canSend: Bool {
        phase == .writing && inboxId != nil && !isEmptyAnswer
            && (!recipients.isEmpty || typed.values.contains { !$0.trimmingCharacters(in: .whitespaces).isEmpty })
    }

    private var isEmptyAnswer: Bool {
        kind == .reply && files.isEmpty && body.allSatisfy(\.isWhitespace)
    }

    /// Send pressed this soon after a mail or the AI's answer came up is about what stood there before: ⌘Return twice in
    /// a reply session, where the next mail comes up with its answer written.
    static let justCameUp: TimeInterval = 1
    /// Presses closer together than this are one key held down.
    static let held: TimeInterval = 0.3

    /// Whether Send is pressed too soon to be about what stands here, or held down since it was.
    private func comesTooSoon() -> Bool {
        guard let cameUp, store.now.timeIntervalSince(cameUp) < Self.justCameUp else { return false }
        self.cameUp = max(cameUp, store.now.addingTimeInterval(Self.held - Self.justCameUp))
        return true
    }

    // MARK: Saving

    /// Whether the server doesn't have what is written, and it is worth keeping.
    var needsSaving: Bool {
        !store.isSample && savedRevision != revision && (draftId != nil || hasContent)
    }

    /// Saves what is written, unless the server has it or there is nothing worth keeping (`anyway`: even so, for a mail
    /// about to go out or to get a file). False when it couldn't, which `saved` says in words. One save runs at a time;
    /// a call during one waits for it.
    @discardableResult
    public func save(anyway: Bool = false) async -> Bool {
        saveTimer?.cancel()
        while let running = saving { _ = await running.value }
        guard needsSaving || (anyway && draftId == nil && !store.isSample) else { return true }
        let task = Task {
            // Gone from here before it ends. A call that waits for it may hear of its end before this one does; still
            // finding it, that call would ask it again and again without ever letting go of the main actor.
            defer { saving = nil }
            return await saveNow()
        }
        saving = task
        defer { followWaiting() }
        return await task.value
    }

    private func saveNow() async -> Bool {
        guard var input = input() else { return true }
        let revision = self.revision
        saved = .saving
        do {
            let draft: Draft
            do {
                draft = try await store.client.saveDraft(input)
            } catch let error as APIError where error.code == .notFound && input.id != nil {
                // Deleted somewhere else: what is written here is kept as a new draft. Its files went with the old one.
                input.id = nil
                version = 0
                draft = try await store.client.saveDraft(input)
                if hasAddedFiles { problem = Self.filesGone }
            }
            if draftId == nil { madeDraft = true }
            take(draft)
            await store.keep(draft)
            savedRevision = revision
            saved = .saved
            return true
        } catch {
            saved = .failed(words(for: error))
            return false
        }
    }

    private var hasAddedFiles: Bool { serverFiles.contains { $0.forwarded != true } }

    // MARK: Sending

    static let filesGone = "This draft was deleted somewhere else, and its files with it. Add them again."
    static let deleted = "This draft was deleted somewhere else. Send it again if it should still go out."

    /// Sends it: held about ten seconds so it can be taken back, or at `date`. False when it stays here, with the
    /// reason in `problem`. The files still going up go first.
    @discardableResult
    public func send(at date: Date? = nil) async -> Bool {
        guard phase == .writing, !isEmptyAnswer, !comesTooSoon() else { return false }
        if let replaced, store.now.timeIntervalSince(replaced.at) < Self.justReplaced { return stay(replaced.words) }
        stopDrafting()
        for field in Field.allCases where !takeTyped(in: field) {
            problem = "“\(typed[field] ?? "")” isn't an email address."
            return false
        }
        guard !recipients.isEmpty else {
            problem = "Say who it goes to first."
            return false
        }
        guard !store.isSample else {
            problem = Onboarding.Sample.noSending
            return false
        }
        problem = nil
        phase = .sending
        await uploading?.value
        if let missing = pendingFiles.first {
            return stay("“\(missing.name)” isn't on the mail yet. Take it off, or add it again.")
        }
        guard await save(anyway: true), let draftId else {
            if case .failed(let words) = saved { return stay(words) }
            return stay("This mail couldn't be saved, so it wasn't sent.")
        }
        // A file that didn't fit after all, or went with a draft deleted somewhere else: not without it.
        if let problem { return stay(problem) }
        if let words = await handOver(draftId, at: date) { return stay(words) }
        finish()
        return true
    }

    /// Asks the server to send the draft as it stands here. Answers why it doesn't go, or nil once it is on its way.
    private func handOver(_ id: String, at date: Date?, again: Bool = false) async -> String? {
        let input = SendInput(
            at: date, undoSeconds: date == nil ? SendInput.undoHold : nil, tz: TimeZone.current.identifier,
            version: version)
        do {
            _ = try await store.sendDraft(id, input)
            return nil
        } catch let error as APIError where error.code == .conflict && inbox?.isPaused != true {
            let listed: [Draft]
            do { listed = try await store.client.listDrafts(ListQuery(limit: 200)).items } catch {
                return words(for: error)
            }
            guard let draft = listed.first(where: { $0.id == id }), draft.state == .draft || draft.state == .failed
            else {
                // Sent already: an answer that got lost, or another device. The window shows how it goes.
                store.startRefresh()
                return nil
            }
            // Something else stands in the way, such as a pause this device hasn't heard of.
            guard draft.version != version else { return words(for: error) }
            // Changed since. When it still says the same it goes, else it is to be read again.
            if replace(with: draft) || again { return Self.changed(draft) }
            return await handOver(id, at: date, again: true)
        } catch let error as APIError where error.code == .notFound {
            let words = hasAddedFiles ? Self.filesGone : Self.deleted
            draftId = nil
            version = 0
            savedRevision = -1
            serverFiles = []
            return words
        } catch {
            return words(for: error)
        }
    }

    /// Back to writing, with the reason.
    private func stay(_ words: String) -> Bool {
        phase = .writing
        problem = words
        return false
    }

    // MARK: Closing

    /// Leaves it: what is written stays a draft, and nothing is kept of a mail nobody wrote in. False when it couldn't
    /// be saved; the composer stays then, and `saved` says why.
    @discardableResult
    public func close() async -> Bool {
        saveTimer?.cancel()
        stopDrafting()
        guard phase == .writing else {
            if phase != .sending { finish() }
            return phase != .sending
        }
        for field in Field.allCases { takeTyped(in: field) }
        await uploading?.value
        if !hasContent {
            // Its own empty draft goes with it, and so does one the person emptied.
            if madeDraft || blank == nil, let draftId { try? await store.removeDraft(id: draftId) }
            finish()
            return true
        }
        guard await save() else { return false }
        finish()
        return true
    }

    /// Throws it away, its draft and files with it. False when the server couldn't be asked: the draft is still there.
    @discardableResult
    public func discard() async -> Bool {
        let before = phase
        saveTimer?.cancel()
        waitingFiles = []
        phase = .sending
        await uploading?.value
        while let running = saving { _ = await running.value }
        if let draftId, !store.isSample {
            do {
                try await store.removeDraft(id: draftId)
            } catch {
                phase = before
                problem = words(for: error)
                return false
            }
        }
        finish()
        return true
    }

    /// Leaves it without saving, when it couldn't be saved and the person says so.
    public func leaveUnsaved() {
        saveTimer?.cancel()
        finish()
    }

    private func finish() {
        lookup?.cancel()
        stopDrafting()
        store.composers.remove(self)
        phase = .finished
    }

    /// What the server's refusal means here.
    func words(for error: any Error) -> String {
        guard let refusal = error as? APIError else { return error.localizedDescription }
        if refusal.code == .unauthorized { store.onUnauthorized?() }
        if refusal.code == .conflict, let inbox, inbox.isPaused { return inbox.pausedWords(.sending) }
        return refusal.message
    }
}
