import Foundation

extension ComposeModel {
    /// Whether Send can be pressed: there is someone to send to, or something typed that may be them.
    public var canSend: Bool {
        phase == .writing && inboxId != nil
            && (!recipients.isEmpty || typed.values.contains { !$0.trimmingCharacters(in: .whitespaces).isEmpty })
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
                // Deleted on another device: what is written here is kept as a new draft. Its files went with the old
                // one.
                input.id = nil
                version = 0
                draft = try await store.client.saveDraft(input)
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

    // MARK: Sending

    /// Sends it: held about ten seconds so it can be taken back, or at `date`. False when it stays here, with the
    /// reason in `problem`. The files still going up go first.
    @discardableResult
    public func send(at date: Date? = nil) async -> Bool {
        guard phase == .writing else { return false }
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
        let input = SendInput(
            at: date, undoSeconds: date == nil ? SendInput.undoHold : nil, tz: TimeZone.current.identifier)
        do {
            _ = try await store.sendDraft(draftId, input)
        } catch let error as APIError where error.code == .conflict && !(inbox?.isPaused ?? false) {
            // Sent already: an answer that got lost, or another device. The window shows how it goes.
            store.startRefresh()
        } catch {
            return stay(words(for: error))
        }
        finish()
        return true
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
