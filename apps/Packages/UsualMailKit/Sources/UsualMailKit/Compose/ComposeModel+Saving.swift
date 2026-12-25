import Foundation

// Saving what is written (docs/contract-sending.md, "Drafts"). Each save names the version it was written over, so it
// never replaces words that haven't shown here; when the server has others, what stands here is kept beside them.

extension ComposeModel {
    /// Why what stands here became a draft of its own.
    enum Parting {
        /// Another device of the person's changed the draft too.
        case changed
        /// It goes out, or went out, without the last changes made here.
        case going, sent
        case deleted
    }

    static let maybeOnItsWay =
        "Your server didn't answer, so this mail may be on its way. You can press Send again: it never goes out twice."
    static let notThisOne = "This one wasn't sent. Press Send again if it should go out."

    static func parted(_ why: Parting, withoutFiles: Bool) -> String {
        let reason =
            switch why {
            case .changed: "This draft was changed on another device too."
            case .going: "This mail is going out as it was before your last changes."
            case .sent: "This mail was sent as it was before your last changes."
            case .deleted: "This draft was deleted on another device."
            }
        let files = withoutFiles ? " Its files aren't on it: add them again." : ""
        return "\(reason) What you see here is a draft of its own now.\(files)"
    }

    /// Whether the server doesn't have what is written, and it is worth keeping.
    var needsSaving: Bool {
        !store.isSample && savedRevision != revision && (draftId != nil || hasContent)
    }

    /// Whether something of it isn't on the server yet: words, files, or the Send that was pressed.
    var isUnsettled: Bool { needsSaving || saving != nil || isAddingFiles || phase == .sending }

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
        guard let input = input() else { return true }
        let revision = self.revision
        saved = .saving
        do {
            let draft = try await put(input)
            known = [input, DraftInput(saying: draft)]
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

    /// Saves it over what this composer knows of, or over what an agent wrote; else as a draft of its own.
    private func put(_ input: DraftInput, tries: Int = 3) async throws -> Draft {
        guard let id = input.id else {
            madeDraft = true
            return try await make(input)
        }
        var input = input
        input.version = version
        do {
            return try await store.client.saveDraft(input)
        } catch let error as APIError where error.code == .conflict || error.code == .notFound {
            switch try await standing(of: id) {
            case .open(let draft):
                guard draft.version != version, tries > 1 else { throw error }
                guard isOurs(draft) || draft.isAnAgents else { return try await part(input, .changed) }
                noticeFiles(of: draft)
                take(draft)
                return try await put(input, tries: tries - 1)
            case .going(let draft):
                pickUp(draft)
                return try await part(input, .going)
            case .sent(let draft):
                pickUp(sent: draft)
                return try await part(input, .sent)
            case .deleted:
                return try await part(input, .deleted)
            }
        } catch {
            if (error as? APIError)?.mayHaveArrived == true { known.append(input) }
            throw error
        }
    }

    /// Makes a draft of it. One that an earlier try made without its answer reaching this device is gone on with, so
    /// that it doesn't stay behind among the drafts.
    private func make(_ input: DraftInput) async throws -> Draft {
        var input = input
        input.id = nil
        input.version = nil
        if !unheard.isEmpty {
            let drafts = try await store.client.listDrafts(ListQuery(limit: 200)).items
            let made = drafts.first { draft in
                draft.state == .draft && draft.id != draftId && store.composers.composer(ofDraft: draft.id) == nil
                    && unheard.contains { $0.isSaid(by: draft) }
            }
            input.id = made?.id
            input.version = made?.version
        }
        do {
            let draft = try await store.client.saveDraft(input)
            unheard = []
            return draft
        } catch {
            if (error as? APIError)?.mayHaveArrived == true { unheard.append(input) }
            throw error
        }
    }

    /// Keeps what stands here as a draft of its own, as the one it was written on went another way, and says so. Files
    /// put on that one stay with it, and those of a forwarded mail taken off there are taken off here too.
    private func part(_ input: DraftInput, _ why: Parting) async throws -> Draft {
        let before = serverFiles
        var draft = try await make(input)
        for file in draft.files ?? [] where !before.contains(where: { $0.id == file.id }) {
            guard let less = try? await store.client.removeDraftFile(draftId: draft.id, fileId: file.id) else { break }
            draft = less
        }
        version = 0
        madeDraft = true
        newer = nil
        unansweredSend = nil
        note = Self.parted(why, withoutFiles: before.contains { $0.forwarded != true })
        replaced = (store.now, Self.notThisOne)
        return draft
    }
}
