import Foundation

/// A file on a mail being written.
public struct ComposeFile: Identifiable, Hashable, Sendable {
    public enum State: Hashable, Sendable {
        /// Waiting its turn, or going up.
        case adding
        case added
        /// Not on the mail, and why.
        case failed(String)
    }

    public let id: String
    public var name: String
    public var mimeType: String
    /// Bytes; 0 while it isn't known.
    public var size: Int
    /// One of the forwarded mail's own.
    public var forwarded = false
    public var state: State
}

extension ComposeModel {
    /// The most files a mail carries (`DRAFT_FILES_MAX` in core).
    static let mostFiles = 50

    /// The mail's files, those on their way last.
    public var files: [ComposeFile] {
        serverFiles.map {
            ComposeFile(
                id: $0.id, name: $0.filename, mimeType: $0.mimeType, size: $0.size, forwarded: $0.forwarded == true,
                state: .added)
        } + pendingFiles
    }

    public var isAddingFiles: Bool { pendingFiles.contains { $0.state == .adding } }

    /// Puts files on the mail, one after another. One that would make it too heavy isn't added, and the problem says so
    /// before anything goes up.
    public func add(_ new: [NewFile]) {
        guard phase == .writing else { return }
        problem = nil
        for file in new {
            if let refusal = refusal(of: file.name, size: file.size ?? 0) {
                problem = refusal
                continue
            }
            let item = ComposeFile(
                id: UUID().uuidString, name: file.name, mimeType: file.mimeType, size: file.size ?? 0, state: .adding)
            pendingFiles.append(item)
            waitingFiles.append((item.id, file))
        }
        upload()
    }

    /// Something the person picked that can't be a file on a mail.
    public func refuse(_ refused: NewFile.Refused) {
        problem = refused.words
    }

    /// Takes a file off. One on its way up stays until it is there.
    public func remove(_ file: ComposeFile) async {
        switch file.state {
        case .adding:
            guard let index = waitingFiles.firstIndex(where: { $0.id == file.id }) else { return }
            waitingFiles.remove(at: index)
            pendingFiles.removeAll { $0.id == file.id }
        case .failed:
            pendingFiles.removeAll { $0.id == file.id }
        case .added:
            guard let draftId else { return }
            let before = serverFiles
            serverFiles.removeAll { $0.id == file.id }
            do {
                let draft = try await store.client.removeDraftFile(draftId: draftId, fileId: file.id)
                takeFiles(draft)
                await store.keep(draft)
                followWaiting()
            } catch {
                serverFiles = before
                problem = words(for: error)
            }
        }
    }

    /// Why a file can't come along, or nil.
    private func refusal(of name: String, size: Int) -> String? {
        let there = files.filter { if case .failed = $0.state { false } else { true } }
        if there.count >= Self.mostFiles { return "A mail carries at most \(Self.mostFiles) files." }
        let limit = store.maxFilesBytes
        guard there.map(\.size).reduce(size, +) > limit else { return nil }
        let most = Self.megabytes(limit)
        return there.isEmpty
            ? "“\(name)” is \(Self.megabytes(size)). A mail carries at most \(most) of files."
            : "“\(name)” doesn't fit: a mail carries at most \(most) of files together."
    }

    static func megabytes(_ bytes: Int) -> String {
        bytes.formatted(.byteCount(style: .file, allowedUnits: [.kb, .mb, .gb]))
    }

    private func upload() {
        guard uploading == nil, !waitingFiles.isEmpty else { return }
        uploading = Task { [weak self] in
            while let self, !waitingFiles.isEmpty {
                let next = waitingFiles.removeFirst()
                await put(next.id, next.file)
            }
            self?.uploading = nil
            self?.followWaiting()
        }
    }

    private func put(_ id: String, _ file: NewFile) async {
        // A sample has no server to keep it.
        guard !store.isSample else { return finish(id, .failed(Onboarding.Sample.noServer)) }
        // The draft it goes on has to be there first.
        guard await save(anyway: true), let draftId else {
            if case .failed(let words) = saved { return finish(id, .failed(words)) }
            return finish(id, .failed("“\(file.name)” couldn't be added."))
        }
        guard let data = try? await Task.detached(operation: { try file.read() }).value else {
            return finish(id, .failed(NewFile.Refused.unreadable(file.name).words))
        }
        // Its size may not have been known before.
        if file.size != data.count {
            pendingFiles.removeAll { $0.id == id }
            if let refusal = refusal(of: file.name, size: data.count) {
                problem = refusal
                return
            }
        }
        do {
            let draft = try await store.client.addDraftFile(
                draftId: draftId, filename: file.name, mimeType: file.mimeType, data: data)
            // In one step, so it never leaves the list between the two.
            pendingFiles.removeAll { $0.id == id }
            takeFiles(draft)
            await store.keep(draft)
        } catch {
            finish(id, .failed(words(for: error)))
        }
    }

    /// The draft as a change of its files left it. With words in it that haven't shown here, only the files are taken:
    /// taking its version too would have the next save go over them.
    private func takeFiles(_ draft: Draft) {
        guard draft.id == draftId else { return }
        if isOurs(draft) { return take(draft) }
        serverFiles = draft.files ?? []
        newer = draft
    }

    private func finish(_ id: String, _ state: ComposeFile.State) {
        guard let index = pendingFiles.firstIndex(where: { $0.id == id }) else { return }
        pendingFiles[index].state = state
    }
}
