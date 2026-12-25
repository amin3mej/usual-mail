import Foundation

// Leaving a mail: kept as a draft, thrown away, or finished before the app goes.

extension ComposeModel {
    static let changedNotThrownAway =
        "This draft was just changed on another device, so it is still there. Throw it away again if you don't need it."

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
            // Its own empty draft goes with it, and so does one the person emptied. Nobody waits for that.
            if madeDraft || blank == nil, let draftId { clearing = Task { await clear(draftId) } }
            finish()
            return true
        }
        guard await save() else { return false }
        finish()
        return true
    }

    /// Removes an emptied draft, unless it says more by now than it did here: another device may have gone on with it.
    private func clear(_ id: String) async {
        while let running = saving { _ = await running.value }
        guard case .open(let draft) = try? await standing(of: id), draft.version == version || isOurs(draft) else {
            return
        }
        try? await store.removeDraft(id: id)
    }

    /// Throws it away, its draft and files with it. False when it is still there: the server couldn't be asked, another
    /// device changed it, which shows then, or it is on its way.
    @discardableResult
    public func discard() async -> Bool {
        let before = phase
        saveTimer?.cancel()
        let files = stopFiles()
        phase = .sending
        guard await throwAway(from: before) else {
            goOn(with: files)
            return false
        }
        finish()
        return true
    }

    private func throwAway(from before: Phase) async -> Bool {
        await uploading?.value
        while let running = saving { _ = await running.value }
        if let draftId, !store.isSample {
            do {
                switch try await standing(of: draftId) {
                case .open(let draft) where draft.version != version && !isOurs(draft):
                    phase = .writing
                    if replace(with: draft) {
                        problem = Self.changedNotThrownAway
                        return false
                    }
                    try await store.removeDraft(id: draftId)
                case .open, .deleted: try await store.removeDraft(id: draftId)
                case .going(let draft):
                    // One shown as planned goes, and its plan with it. Any other the person thought still here.
                    guard case .planned = before, draft.state == .queued else {
                        showGoing(draft)
                        return false
                    }
                    try await store.removeDraft(id: draftId)
                case .sent:
                    phase = .gone(Self.alreadySent)
                    store.startRefresh()
                    return false
                }
            } catch {
                phase = before
                problem = words(for: error)
                return false
            }
        }
        return true
    }

    /// Leaves it without saving, when it couldn't be saved and the person says so.
    public func leaveUnsaved() {
        saveTimer?.cancel()
        finish()
    }

    func finish() {
        lookup?.cancel()
        stopDrafting()
        store.composers.remove(self)
        phase = .finished
    }

    /// For an app about to go: waits for the Send that was pressed and for files going up, and saves the rest. False when
    /// the server doesn't have it all, or the mail didn't go out.
    func settle() async -> Bool {
        if let sending { return await sending.value }
        await uploading?.value
        return await save()
    }
}
